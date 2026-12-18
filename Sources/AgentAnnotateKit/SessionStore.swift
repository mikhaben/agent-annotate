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

@MainActor
final class SessionStore: SessionArchive {
    typealias Discard = (URL) throws -> Void

    static let thumbnailBudget = 48 * 1024 * 1024
    nonisolated static let stagingPrefix = ".incoming-"
    nonisolated static let replacedPrefix = ".replaced-"

    let root: URL
    private let discard: Discard
    private let thumbnails = NSCache<NSString, CGImage>()
    private(set) var hidden: Set<String> = []
    private var saving: Task<SavedSession, any Error>?
    var changed: (() -> Void)?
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
        let previous = saving
        let root = root
        let task = Task.detached(priority: .userInitiated) {
            _ = await previous?.result
            do {
                return try Self.commit(session, root: root)
            } catch {
                throw HistorySaveFailure.describe(error, root: root, free: Self.freeSpace(at: root))
            }
        }
        saving = task
        let saved = try await task.value
        forgetThumbnails()
        if saved.hasVideo { measure(saved.id) }
        changed?()
    }

    private nonisolated static func commit(_ session: FinishedSession, root: URL) throws -> SavedSession {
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
            }
            var names: [String] = []
            for (index, png) in session.screenshots.enumerated() {
                let name = "\(index + 1).png"
                try png.write(to: staging.appendingPathComponent(name), options: .withoutOverwriting)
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
            let existing = stored(in: root).first { $0.manifest?.startedAt == session.startedAt }
            let manifest = SessionManifest(startedAt: session.startedAt, finishedAt: session.finishedAt,
                                           target: session.target, copiedText: session.copiedText,
                                           instructions: session.instructions, spokenNotes: session.spokenNotes,
                                           screenshots: names, video: videoName, videoSeconds: nil, voice: takes,
                                           voiceProvider: session.voiceProvider, voiceModel: session.voiceModel,
                                           notesShots: session.notesShots.map { .init(captured: $0.captured, kept: $0.kept) })
            try write(manifest, in: staging)
            let id: String
            if let existing {
                id = existing.id
                try swap(staging, into: existing.folder, root: root)
            } else {
                id = uniqueID(for: session.finishedAt, root: root)
                try files.moveItem(at: staging, to: root.appendingPathComponent(id, isDirectory: true))
            }
            return SavedSession(id: id, hasVideo: videoName != nil)
        } catch {
            if let movedVideo { try? files.moveItem(at: movedVideo.to, to: movedVideo.from) }
            try? files.removeItem(at: staging)
            throw error
        }
    }

    private nonisolated static func swap(_ staging: URL, into folder: URL, root: URL) throws {
        let files = FileManager.default
        let aside = root.appendingPathComponent(replacedPrefix + UUID().uuidString, isDirectory: true)
        try files.moveItem(at: folder, to: aside)
        do {
            try files.moveItem(at: staging, to: folder)
        } catch {
            try? files.moveItem(at: aside, to: folder)
            throw error
        }
        try? files.removeItem(at: aside)
    }

    private func measure(_ id: String) {
        Task { [weak self] in
            guard let self, let session = session(id), let video = session.manifest?.video,
                  let seconds = await measureVideo(session.file(video)),
                  var latest = self.session(id)?.manifest, latest.video == video else { return }
            latest.videoSeconds = seconds
            try? update(id, latest)
        }
    }

    nonisolated static func write(_ manifest: SessionManifest, in folder: URL) throws {
        let data = try SessionManifest.encoder().encode(manifest)
        try data.write(to: folder.appendingPathComponent(SessionManifest.fileName), options: .atomic)
    }

    func update(_ id: String, _ manifest: SessionManifest) throws {
        guard let session = session(id) else {
            throw HistorySaveFailure(reason: "the session is no longer in History.")
        }
        do {
            try Self.write(manifest, in: session.folder)
        } catch {
            throw HistorySaveFailure.describe(error, root: root, free: freeSpace())
        }
        changed?()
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

    private nonisolated static func load(_ folder: URL, created: Date) -> StoredSession {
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
            forgetThumbnails()
            changed?()
        }
        guard files.fileExists(atPath: folder.path) else { return }
        try discard(folder)
    }

    func expired(before cutoff: Date, keeping: Set<String>) -> [StoredSession] {
        sessions(includingHidden: true).filter { $0.date < cutoff && !keeping.contains($0.id) }
    }

    func sweepStaging() {
        guard let items = try? files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: []) else { return }
        for item in items where [Self.stagingPrefix, Self.replacedPrefix].contains(where: item.lastPathComponent.hasPrefix) {
            try? files.removeItem(at: item)
        }
    }

    func image(_ session: StoredSession, _ index: Int) -> Data? {
        session.screenshot(index).flatMap { try? Data(contentsOf: $0) }
    }

    func thumbnail(_ session: StoredSession, _ index: Int, maxPixels: Int) -> CGImage? {
        guard let url = session.screenshot(index) else { return nil }
        let key = "\(session.id)/\(index)/\(maxPixels)" as NSString
        if let cached = thumbnails.object(forKey: key) { return cached }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: maxPixels,
                  kCGImageSourceCreateThumbnailWithTransform: true,
              ] as CFDictionary) else { return nil }
        thumbnails.setObject(image, forKey: key, cost: image.bytesPerRow * image.height)
        return image
    }

    private func forgetThumbnails() {
        thumbnails.removeAllObjects()
    }
}
