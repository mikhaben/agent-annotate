import AppKit
import AVFoundation

struct HistorySaveFailure: LocalizedError, Equatable {
    let reason: String
    var errorDescription: String? { "Not saved to History: \(reason)" }

    static func describe(_ error: any Error, root: URL, free: Int64?) -> HistorySaveFailure {
        if let failure = error as? HistorySaveFailure { return failure }
        let ns = error as NSError
        let posix = (ns.userInfo[NSUnderlyingErrorKey] as? NSError).flatMap { $0.domain == NSPOSIXErrorDomain ? $0.code : nil }
            ?? (ns.domain == NSPOSIXErrorDomain ? ns.code : nil)
        if (ns.domain == NSCocoaErrorDomain && ns.code == NSFileWriteOutOfSpaceError) || posix == Int(ENOSPC) {
            let left = free.map { ", " + ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) + " free" } ?? ""
            return HistorySaveFailure(reason: "the disk is full\(left).")
        }
        if (ns.domain == NSCocoaErrorDomain && [NSFileWriteNoPermissionError, NSFileReadNoPermissionError].contains(ns.code))
            || posix == Int(EACCES) || posix == Int(EPERM) || posix == Int(EROFS) {
            return HistorySaveFailure(reason: "Annotate can’t write to \(root.path).")
        }
        return HistorySaveFailure(reason: error.localizedDescription)
    }
}

struct SavedSession: Sendable {
    let id: String
    let hasVideo: Bool
}

enum SaveStep: CaseIterable, Sendable {
    case movieMoved, filesWritten, manifestWritten, setAside, replaced
}

@MainActor
final class SessionStore: SessionArchive {
    typealias Discard = (URL) throws -> Void

    static let thumbnailBudget = 48 * 1024 * 1024
    nonisolated static let stagingPrefix = ".incoming-"
    nonisolated static let replacedPrefix = ".replaced-"
    nonisolated static let deletedPrefix = ".deleted-"
    nonisolated static let recoveredTarget = "Recovered video"

    let root: URL
    private let discard: Discard
    private let thumbnails = NSCache<NSString, CGImage>()
    private let decoding = PixelBudget()
    private var revisions: [String: Int] = [:]
    private(set) var hidden: Set<String> = []
    private var writing: Task<Void, Never>?
    private var saves = 0
    var changed: (() -> Void)?
    var savedAgain: ((String) -> Void)?
    var reached: @Sendable (SaveStep) -> Void = { _ in }
    var measureVideo: (URL) async -> Double? = { url in
        guard let duration = try? await AVURLAsset(url: url).load(.duration), duration.isNumeric else { return nil }
        return duration.seconds
    }

    init(root: URL, discard: @escaping Discard) {
        self.root = root
        self.discard = discard
        thumbnails.totalCostLimit = Self.thumbnailBudget
    }

    static func live() -> SessionStore {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return SessionStore(root: support.appendingPathComponent("Annotate/Sessions", isDirectory: true)) { url in
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        }
    }

    private var files: FileManager { .default }

    func save(_ session: FinishedSession) async throws {
        saves += 1
        defer { saves -= 1 }
        if !hidden.isEmpty, let id = sessions(includingHidden: true).first(where: { $0.manifest?.startedAt == session.startedAt })?.id {
            keep(id)
        }
        let reached = reached
        let saved = try await write { root in try Self.commit(session, root: root, reached: reached) }
        keep(saved.id)
        revisions[saved.id, default: 0] += 1
        if saved.hasVideo { measure(saved.id) }
        changed?()
    }

    private func keep(_ id: String) {
        if hidden.contains(id) { savedAgain?(id) }
    }

    func write<Value: Sendable>(_ work: @escaping @Sendable (URL) throws -> Value) async throws -> Value {
        let previous = writing
        let root = root
        let task = Task.detached(priority: .userInitiated) {
            await previous?.value
            do {
                return try work(root)
            } catch {
                throw HistorySaveFailure.describe(error, root: root, free: Self.freeSpace(at: root))
            }
        }
        writing = Task.detached { _ = await task.result }
        return try await task.value
    }

    func savesSettled() async {
        while saves > 0 {
            await writing?.value
            await Task.yield()
        }
    }

    private nonisolated static func commit(_ session: FinishedSession, root: URL,
                                                   reached: (SaveStep) -> Void) throws -> SavedSession {
        let files = FileManager.default
        try files.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let staging = root.appendingPathComponent(stagingPrefix + UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var movedVideo: (from: URL, to: URL)?
        do {
            var videoName: String?
            if let video = session.video {
                let ext = video.pathExtension.isEmpty ? "mov" : video.pathExtension
                let destination = staging.appendingPathComponent("video." + ext)
                try files.moveItem(at: video, to: destination)
                movedVideo = (video, destination)
                videoName = destination.lastPathComponent
                reached(.movieMoved)
            }
            var names: [String] = []
            for (index, png) in session.screenshots.enumerated() {
                let name = "\(index + 1).png"
                try png.write(to: staging.appendingPathComponent(name), options: .atomic)
                names.append(name)
            }
            var takes: [SessionManifest.Take] = []
            for (index, take) in session.voice.enumerated() {
                var file: String?
                if !take.samples.isEmpty {
                    let name = "voice-\(index + 1).m4a"
                    try SessionAudio.write(take.samples, sampleRate: take.sampleRate, to: staging.appendingPathComponent(name))
                    file = name
                }
                takes.append(SessionManifest.Take(file: file, seconds: Double(take.samples.count) / max(take.sampleRate, 1),
                                                  transcript: take.transcript, screenshot: take.screenshot,
                                                  firstSample: take.timing.firstSample,
                                                  observedOffset: take.timing.observedOffset))
            }
            reached(.filesWritten)
            let manifest = SessionManifest(startedAt: session.startedAt, finishedAt: session.finishedAt,
                                           target: session.target, copiedText: session.copiedText,
                                           instructions: session.instructions, spokenNotes: session.spokenNotes,
                                           originalNotes: session.originalNotes,
                                           screenshots: names, video: videoName, videoSeconds: nil, voice: takes,
                                           voiceProvider: session.voiceProvider, voiceModel: session.voiceModel,
                                           notesShots: session.notesShots.map { .init(captured: $0.captured, kept: $0.kept) })
            try write(manifest, in: staging)
            reached(.manifestWritten)
            let id = try place(staging, startedAt: session.startedAt, finishedAt: session.finishedAt, root: root, reached: reached)
            return SavedSession(id: id, hasVideo: videoName != nil)
        } catch {
            if let movedVideo {
                do { try files.moveItem(at: movedVideo.to, to: movedVideo.from) } catch {
                    let cause = HistorySaveFailure.describe(error, root: root, free: freeSpace(at: root)).reason
                    throw HistorySaveFailure(reason: cause + " The video returns to History the next time Annotate opens.")
                }
            }
            try? files.removeItem(at: staging)
            throw error
        }
    }

    private nonisolated static func place(_ staging: URL, startedAt: Date, finishedAt: Date, root: URL,
                                          reached: (SaveStep) -> Void) throws -> String {
        let files = FileManager.default
        guard let existing = stored(in: root).first(where: { $0.manifest?.startedAt == startedAt }) else {
            let id = uniqueID(for: finishedAt, root: root)
            try files.moveItem(at: staging, to: root.appendingPathComponent(id, isDirectory: true))
            return id
        }
        let aside = root.appendingPathComponent(replacedPrefix + existing.id, isDirectory: true)
        try? files.removeItem(at: aside)
        try files.moveItem(at: existing.folder, to: aside)
        reached(.setAside)
        do {
            try files.moveItem(at: staging, to: existing.folder)
        } catch {
            try? files.moveItem(at: aside, to: existing.folder)
            throw error
        }
        reached(.replaced)
        try? files.removeItem(at: aside)
        return existing.id
    }

    private func measure(_ id: String) {
        Task { [weak self] in
            guard let self, let session = session(id), let video = session.manifest?.video,
                  let seconds = await measureVideo(session.file(video)) else { return }
            _ = try? await update(id) { latest in
                guard latest.video == video else { return nil }
                var measured = latest
                measured.videoSeconds = seconds
                return measured
            }
        }
    }

    nonisolated static func write(_ manifest: SessionManifest, in folder: URL) throws {
        let data = try SessionManifest.encoder().encode(manifest)
        try data.write(to: folder.appendingPathComponent(SessionManifest.fileName), options: .atomic)
    }

    func update(_ id: String, _ change: @escaping @Sendable (SessionManifest) -> SessionManifest?) async throws -> Bool {
        let updated = try await write { root in
            let folder = root.appendingPathComponent(id, isDirectory: true)
            guard let latest = Self.load(folder, created: .distantPast).manifest else {
                throw HistorySaveFailure(reason: "the session is no longer in History.")
            }
            guard let next = change(latest) else { return false }
            try Self.write(next, in: folder)
            return true
        }
        changed?()
        return updated
    }

    private nonisolated static func uniqueID(for date: Date, root: URL) -> String {
        let files = FileManager.default
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let base = formatter.string(from: date)
        var id = base
        var counter = 2
        while files.fileExists(atPath: root.appendingPathComponent(id).path) {
            id = "\(base) \(counter)"
            counter += 1
        }
        return id
    }

    func freeSpace() -> Int64? {
        Self.freeSpace(at: root)
    }

    nonisolated static func freeSpace(at root: URL) -> Int64? {
        let files = FileManager.default
        var probe = root
        while !files.fileExists(atPath: probe.path), probe.pathComponents.count > 1 { probe.deleteLastPathComponent() }
        return (try? probe.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage
    }

    func sessions(includingHidden: Bool = false) -> [StoredSession] {
        Self.stored(in: root).filter { includingHidden || !hidden.contains($0.id) }
    }

    private nonisolated static func stored(in root: URL) -> [StoredSession] {
        guard let folders = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey, .creationDateKey],
                                                           options: [.skipsHiddenFiles]) else { return [] }
        return folders.compactMap { folder -> StoredSession? in
            let values = try? folder.resourceValues(forKeys: [.isDirectoryKey, .creationDateKey])
            guard values?.isDirectory == true else { return nil }
            return load(folder, created: values?.creationDate ?? .distantPast)
        }
        .sorted { $0.date == $1.date ? $0.id > $1.id : $0.date > $1.date }
    }

    func session(_ id: String) -> StoredSession? {
        let folder = root.appendingPathComponent(id, isDirectory: true)
        var directory: ObjCBool = false
        guard files.fileExists(atPath: folder.path, isDirectory: &directory), directory.boolValue else { return nil }
        let created = (try? folder.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast
        return Self.load(folder, created: created)
    }

    private struct Version: Decodable { let version: Int }

    nonisolated static func load(_ folder: URL, created: Date) -> StoredSession {
        let id = folder.lastPathComponent
        let file = folder.appendingPathComponent(SessionManifest.fileName)
        guard let data = try? Data(contentsOf: file) else {
            return StoredSession(id: id, folder: folder, date: created,
                                 content: .unreadable("Its \(SessionManifest.fileName) is missing or can’t be read."))
        }
        let decoder = SessionManifest.decoder()
        guard let version = try? decoder.decode(Version.self, from: data) else {
            return StoredSession(id: id, folder: folder, date: created, content: .unreadable("Its \(SessionManifest.fileName) is damaged."))
        }
        guard version.version <= SessionManifest.currentVersion else {
            return StoredSession(id: id, folder: folder, date: created,
                                 content: .unreadable("A newer version of Annotate saved it (format \(version.version))."))
        }
        guard let manifest = try? decoder.decode(SessionManifest.self, from: data) else {
            return StoredSession(id: id, folder: folder, date: created, content: .unreadable("Its \(SessionManifest.fileName) is damaged."))
        }
        return StoredSession(id: id, folder: folder, date: manifest.finishedAt, content: .readable(manifest))
    }

    func hide(_ id: String) {
        hidden.insert(id)
        changed?()
    }

    func restore(_ id: String) {
        guard hidden.remove(id) != nil else { return }
        changed?()
    }

    func remove(_ id: String) throws {
        let folder = root.appendingPathComponent(id, isDirectory: true)
        defer {
            hidden.remove(id)
            revisions[id, default: 0] += 1
            changed?()
        }
        guard files.fileExists(atPath: folder.path) else { return }
        try discard(folder)
    }

    func contentsChanged(_ id: String) {
        revisions[id, default: 0] += 1
        changed?()
    }

    func discardDeleted(_ folder: URL) throws {
        for name in try files.contentsOfDirectory(atPath: folder.path) {
            do {
                try discard(folder.appendingPathComponent(name))
            } catch {
                throw HistorySaveFailure(reason: "\(name) could not go to the Trash, and Annotate tries again the next time it opens: \(error.localizedDescription)")
            }
        }
        try files.removeItem(at: folder)
    }

    func expired(before cutoff: Date, keeping: Set<String>) -> [StoredSession] {
        sessions(includingHidden: true).filter { $0.date < cutoff && !keeping.contains($0.id) }
    }

    func recover() -> HistorySaveFailure? {
        var failure: HistorySaveFailure?
        for aside in leftovers(Self.replacedPrefix) {
            let folder = root.appendingPathComponent(String(aside.lastPathComponent.dropFirst(Self.replacedPrefix.count)), isDirectory: true)
            do {
                if files.fileExists(atPath: folder.path) {
                    try files.removeItem(at: aside)
                } else {
                    try files.moveItem(at: aside, to: folder)
                }
            } catch {
                failure = HistorySaveFailure.describe(error, root: root, free: freeSpace())
            }
        }
        for deleted in leftovers(Self.deletedPrefix) {
            do { try discardDeleted(deleted) } catch { failure = HistorySaveFailure.describe(error, root: root, free: freeSpace()) }
        }
        for staging in leftovers(Self.stagingPrefix) {
            do {
                guard let manifest = try Self.recoveredManifest(staging) else {
                    try files.removeItem(at: staging)
                    continue
                }
                let id = try Self.place(staging, startedAt: manifest.startedAt, finishedAt: manifest.finishedAt, root: root) { _ in }
                if manifest.video != nil { measure(id) }
            } catch {
                failure = HistorySaveFailure.describe(error, root: root, free: freeSpace())
            }
        }
        return failure
    }

    private func leftovers(_ prefix: String) -> [URL] {
        let items = (try? files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [])) ?? []
        return items.filter { $0.lastPathComponent.hasPrefix(prefix) }
    }

    private nonisolated static func recoveredManifest(_ staging: URL) throws -> SessionManifest? {
        let files = FileManager.default
        let created = (try? staging.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? Date()
        if let manifest = load(staging, created: created).manifest { return manifest }
        let names = try files.contentsOfDirectory(atPath: staging.path)
        guard let video = names.first(where: { $0.hasPrefix("video.") }) else { return nil }
        let manifest = SessionManifest(startedAt: created, finishedAt: created, target: recoveredTarget, copiedText: "",
                                       instructions: "", spokenNotes: "",
                                       screenshots: Array((1...).lazy.map { "\($0).png" }.prefix { names.contains($0) }),
                                       video: video, videoSeconds: nil, voice: [], voiceProvider: nil, voiceModel: nil, notesShots: [])
        try write(manifest, in: staging)
        return manifest
    }

    func image(_ session: StoredSession, _ index: Int) -> Data? {
        session.screenshot(index).flatMap { try? Data(contentsOf: $0) }
    }

    private func thumbnailKey(_ session: StoredSession, _ index: Int, _ maxPixels: Int) -> NSString {
        "\(session.id)/\(revisions[session.id, default: 0])/\(index)/\(maxPixels)" as NSString
    }

    func readyThumbnail(_ session: StoredSession, _ index: Int, maxPixels: Int) -> CGImage? {
        thumbnails.object(forKey: thumbnailKey(session, index, maxPixels))
    }

    func thumbnail(_ session: StoredSession, _ index: Int, maxPixels: Int) async -> CGImage? {
        if let ready = readyThumbnail(session, index, maxPixels: maxPixels) { return ready }
        guard let url = session.screenshot(index) else { return nil }
        let key = thumbnailKey(session, index, maxPixels)
        guard let image = await ShownPicture.shrink(url, maxPixels: maxPixels, budget: decoding) else { return nil }
        thumbnails.setObject(image, forKey: key, cost: image.bytesPerRow * image.height)
        return image
    }
}
