import Foundation

enum SessionItem: Equatable, Sendable {
    case screenshot(String)
    case video
    case words
}

enum ItemRemoval: Sendable {
    case removed, lastItem, missing
}

extension SessionManifest {
    var isEmpty: Bool {
        screenshots.isEmpty && video == nil && voice.isEmpty && instructions.isEmpty && spokenNotes.isEmpty && copiedText.isEmpty
    }

    func removing(_ item: SessionItem) -> (manifest: SessionManifest, files: [String])? {
        var next = self
        switch item {
        case let .screenshot(name):
            guard let index = screenshots.firstIndex(of: name) else { return nil }
            next.screenshots.remove(at: index)
            let kept = notesShots.indices.filter { notesShots[$0].kept }.sorted { notesShots[$0].captured < notesShots[$1].captured }
            if kept.indices.contains(index) { next.notesShots[kept[index]].kept = false }
            next.voice = voice.map { take in
                var take = take
                if let shot = take.screenshot, shot >= index { take.screenshot = shot > 0 ? shot - 1 : nil }
                return take
            }
            next.spokenNotes = SpokenNotes.removing(shot: index, from: spokenNotes, leaving: next.screenshots.count)
            if copiedText == Self.copied(instructions, spokenNotes) {
                next.copiedText = Self.copied(instructions, next.spokenNotes)
            }
            return (next, [name])
        case .video:
            guard let video else { return nil }
            next.video = nil
            next.videoSeconds = nil
            return (next, [video])
        case .words:
            guard hasVoice || !copiedText.isEmpty || !instructions.isEmpty || !spokenNotes.isEmpty else { return nil }
            next.voice = []
            next.voiceProvider = nil
            next.voiceModel = nil
            next.instructions = ""
            next.spokenNotes = ""
            next.copiedText = ""
            return (next, voice.compactMap(\.file))
        }
    }

    private static func copied(_ instructions: String, _ notes: String) -> String {
        SpokenNotes.join(instructions: instructions, notes: notes.isEmpty ? nil : notes)
    }
}

extension SpokenNotes {
    static func removing(shot removed: Int, from notes: String, leaving shots: Int) -> String {
        let lines = SpokenLine.parse(notes)
        guard !lines.isEmpty else { return notes }
        guard shots > 1 else { return ([heading] + [lines.map(\.text).joined(separator: " ")]).joined(separator: "\n") }
        var result: [(shot: Int?, text: String, moved: Bool)] = []
        for line in lines {
            let moved = line.shot == removed
            let shot = line.shot.flatMap { $0 < removed ? $0 : $0 > 0 ? $0 - 1 : nil }
            if let last = result.last, last.shot == shot, last.moved || moved || shot != nil {
                result[result.count - 1] = (shot, last.text + " " + line.text, last.moved || moved)
            } else {
                result.append((shot, line.text, moved))
            }
        }
        return ([heading] + result.map { line in line.shot.map { "[\($0 + 1)] \(line.text)" } ?? line.text }).joined(separator: "\n")
    }
}

extension SessionStore {
    func remove(_ item: SessionItem, from id: String) async throws -> ItemRemoval {
        let (removal, files) = try await write { root -> (ItemRemoval, [String]) in
            let folder = root.appendingPathComponent(id, isDirectory: true)
            guard let change = Self.load(folder, created: .distantPast).manifest?.removing(item) else { return (.missing, []) }
            guard !change.manifest.isEmpty else { return (.lastItem, []) }
            try Self.write(change.manifest, in: folder)
            return (.removed, change.files)
        }
        guard case .removed = removal else { return removal }
        defer { contentsChanged(id) }
        for name in files { try discardFile(name, of: id) }
        return removal
    }
}
