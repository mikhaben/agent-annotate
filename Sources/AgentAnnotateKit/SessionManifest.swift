import Foundation

struct SessionManifest: Codable, Equatable {
    static let currentVersion = 1
    static let fileName = "session.json"

    struct Take: Codable, Equatable {
        var file: String?
        var seconds: Double
        var transcript: String?
        var screenshot: Int?
        var firstSample: UInt64?
        var observedOffset: UInt64?

        var timing: TakeTiming { TakeTiming(firstSample: firstSample, observedOffset: observedOffset) }
    }

    struct Shot: Codable, Equatable {
        var captured: UInt64
        var kept: Bool
    }

    var version = Self.currentVersion
    var startedAt: Date
    var finishedAt: Date
    var target: String
    var copiedText: String
    var instructions: String
    var spokenNotes: String
    var screenshots: [String]
    var video: String?
    var videoSeconds: Double?
    var voice: [Take]
    var voiceProvider: String?
    var voiceModel: String?
    var notesShots: [Shot]

    var voiceSeconds: Double { voice.reduce(0) { $0 + $1.seconds } }
    var voiceAudio: [Take] { voice.filter { $0.file != nil } }
    var untranscribed: Bool { voice.contains { $0.transcript == nil } }
    var hasVoice: Bool { !voice.isEmpty }

    var shotTimes: [NotesShot] { notesShots.map { NotesShot(captured: $0.captured, kept: $0.kept) } }

    var contents: String {
        var parts: [String] = []
        if !screenshots.isEmpty {
            parts.append("\(screenshots.count) screenshot" + (screenshots.count == 1 ? "" : "s"))
        }
        if video != nil { parts.append(videoSeconds.map { "Video " + Self.clock($0) } ?? "Video") }
        if untranscribed {
            parts.append("Voice not transcribed")
        } else if hasVoice {
            parts.append(video == nil ? "Voice " + Self.clock(voiceSeconds) : "voice")
        }
        if !hasVoice, !instructions.isEmpty { parts.append("Text") }
        return parts.isEmpty ? "Empty" : parts.joined(separator: " · ")
    }

    var provider: Provider? { voiceProvider.flatMap(Provider.init(rawValue:)) }

    func replacing(_ expected: SessionManifest, with next: SessionManifest) -> SessionManifest? {
        var expected = expected
        expected.videoSeconds = videoSeconds
        guard self == expected else { return nil }
        var next = next
        next.videoSeconds = videoSeconds
        return next
    }

    static func clock(_ seconds: Double) -> String {
        let whole = max(0, Int(seconds.rounded(.down)))
        return "\(whole / 60):" + String(format: "%02d", whole % 60)
    }

    static func decoder() -> JSONDecoder {
        JSONDecoder()
    }

    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return encoder
    }
}

struct StoredSession: Equatable {
    enum Content: Equatable {
        case readable(SessionManifest)
        case unreadable(String)
    }

    let id: String
    let folder: URL
    let date: Date
    var content: Content

    var manifest: SessionManifest? {
        if case let .readable(manifest) = content { manifest } else { nil }
    }

    var title: String { manifest?.target ?? "Unreadable session" }

    func file(_ name: String) -> URL { folder.appendingPathComponent(name) }

    func screenshot(_ index: Int) -> URL? {
        guard let names = manifest?.screenshots, names.indices.contains(index) else { return nil }
        return file(names[index])
    }

    var screenshotURLs: [URL] { manifest?.screenshots.map(file) ?? [] }
}

struct SpokenLine: Equatable {
    let shot: Int?
    let text: String

    static func parse(_ notes: String) -> [SpokenLine] {
        notes.split(whereSeparator: \.isNewline).map(String.init).filter { $0 != SpokenNotes.heading }
            .compactMap { line in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard !trimmed.isEmpty else { return nil }
                if trimmed.hasPrefix("["), let close = trimmed.firstIndex(of: "]"),
                   let label = Int(trimmed[trimmed.index(after: trimmed.startIndex)..<close]), label > 0 {
                    let rest = trimmed[trimmed.index(after: close)...].trimmingCharacters(in: .whitespaces)
                    return SpokenLine(shot: label - 1, text: rest)
                }
                return SpokenLine(shot: nil, text: trimmed)
            }
    }

    static func subtitles(_ notes: String, shots: Int) -> [String] {
        var result = [String](repeating: "", count: max(shots, 0))
        guard !result.isEmpty else { return result }
        let lines = parse(notes)
        for line in lines {
            let index = min(max(line.shot ?? 0, 0), result.count - 1)
            result[index] = result[index].isEmpty ? line.text : result[index] + " " + line.text
        }
        guard lines.contains(where: { $0.shot == nil }) else { return result }
        let whole = lines.map { line in line.shot.map { "[\($0 + 1)] " + line.text } ?? line.text }.joined(separator: "\n")
        if lines.allSatisfy({ $0.shot == nil }) { return result.map { _ in whole } }
        return result.map { $0.isEmpty ? whole : $0 }
    }
}
