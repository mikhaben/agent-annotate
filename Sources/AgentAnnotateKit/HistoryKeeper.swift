import Foundation
import VikyEngineCore

struct HistoryNotice {
    var text: String
    var action: String?
    var alert = false
    var perform: (() -> Void)?
}

@MainActor
final class HistoryKeeper {
    static let retentionDefaultsKey = "sessionRetentionDays"
    static let retentionChoices = [7, 30]
    static let defaultRetention = 30
    static let undoWindow = Duration.seconds(6)
    static let purgeInterval = Duration.seconds(24 * 60 * 60)

    let store: SessionStore
    let defaults: UserDefaults
    let now: () -> Date
    let credential: () throws -> VoiceCredential
    let makeTranscriber: (VoiceChoice, String) -> any STTEngine
    var notify: ((HistoryNotice) -> Void)?
    var openProviders: (() -> Void)?
    var changed: (() -> Void)?
    var deletionsKept: (() -> Void)?
    var undoWindow = HistoryKeeper.undoWindow
    var pendingNotice: HistoryNotice?

    private var pins: [String: Int] = [:]
    private var deletions: Set<String> = []
    private var deletionCountdown: Countdown?
    private var daily: Task<Void, Never>?
    private var observer: (any NSObjectProtocol)?
    private var appliedDays: Int?
    private(set) var purged: (count: Int, days: Int)?
    private(set) var transcribing: [String: VoiceChoice] = [:]
    private var jobs: [String: Task<Void, Never>] = [:]

    init(store: SessionStore, defaults: UserDefaults, now: @escaping () -> Date = Date.init,
         credential: @escaping () throws -> VoiceCredential,
         makeTranscriber: @escaping (VoiceChoice, String) -> any STTEngine) {
        self.store = store
        self.defaults = defaults
        self.now = now
        self.credential = credential
        self.makeTranscriber = makeTranscriber
        store.changed = { [weak self] in self?.changed?() }
        store.savedAgain = { [weak self] id in
            guard let self, deletions.contains(id) else { return }
            undoDelete(id)
            deletionsKept?()
        }
    }

    var retentionDays: Int {
        let stored = defaults.integer(forKey: Self.retentionDefaultsKey)
        return Self.retentionChoices.contains(stored) ? stored : Self.defaultRetention
    }

    func start() {
        guard observer == nil else { return }
        if let failure = store.recover() {
            notify?(HistoryNotice(text: "Couldn’t bring back an interrupted session: \(failure.reason)", alert: true))
        }
        appliedDays = retentionDays
        purge()
        observer = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: defaults,
                                                          queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.retentionMayHaveChanged() }
        }
        daily = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: Self.purgeInterval) } catch { return }
                self?.purge()
            }
        }
    }

    func stop() {
        commitDeletions()
        daily?.cancel()
        daily = nil
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        for job in jobs.values { job.cancel() }
        jobs = [:]
        transcribing = [:]
    }

    func retentionMayHaveChanged() {
        let days = retentionDays
        guard days != appliedDays else { return }
        appliedDays = days
        purge()
    }

    func purge() {
        let days = retentionDays
        let cutoff = now().addingTimeInterval(-Double(days) * 24 * 60 * 60)
        let expired = store.expired(before: cutoff, keeping: Set(pins.keys).union(deletions))
        guard !expired.isEmpty else { return }
        var removed = 0
        var failures: [String] = []
        for session in expired {
            do {
                try store.remove(session.id)
                removed += 1
            } catch {
                failures.append(error.localizedDescription)
            }
        }
        if removed > 0 { purged = (removed + (purged?.count ?? 0), days) }
        if let reason = failures.first {
            notify?(HistoryNotice(text: "Couldn’t delete \(failures.count) old session\(failures.count == 1 ? "" : "s"): \(reason)",
                                  alert: true))
        }
        changed?()
    }

    func takePurgeNote() -> String? {
        guard let purged else { return nil }
        self.purged = nil
        return "Deleted \(purged.count) session\(purged.count == 1 ? "" : "s") older than \(purged.days) days."
    }

    func pin(_ id: String) { pins[id, default: 0] += 1 }

    func unpin(_ id: String) {
        guard let count = pins[id] else { return }
        if count > 1 {
            pins[id] = count - 1
            return
        }
        pins[id] = nil
        purge()
    }

    var pinned: Set<String> { Set(pins.keys) }

    var pendingDeletions: Set<String> { deletions }

    @discardableResult
    func delete(_ id: String) -> Countdown? {
        guard deletions.insert(id).inserted else { return deletionCountdown }
        stopTranscribing(id)
        store.hide(id)
        deletionCountdown?.stop()
        let countdown = Countdown(undoWindow) { [weak self] in self?.deletionsDue() }
        deletionCountdown = countdown
        return countdown
    }

    private func deletionsDue() {
        let due = deletionCountdown
        Task { [weak self] in
            await self?.store.savesSettled()
            guard let self, deletionCountdown === due else { return }
            commitDeletions()
        }
    }

    func undoDeletions() {
        deletionCountdown?.stop()
        deletionCountdown = nil
        for id in deletions { undoDelete(id) }
    }

    func undoDelete(_ id: String) {
        guard deletions.remove(id) != nil else { return }
        store.restore(id)
    }

    func commitDeletion(_ id: String) {
        guard deletions.remove(id) != nil else { return }
        do {
            try store.remove(id)
        } catch {
            store.restore(id)
            notify?(HistoryNotice(text: "Couldn’t move the session to the Trash: \(error.localizedDescription)", alert: true))
        }
    }

    func commitDeletions() {
        deletionCountdown?.stop()
        deletionCountdown = nil
        for id in deletions { commitDeletion(id) }
    }
}

extension HistoryKeeper {
    enum AudioState: Equatable {
        case none
        case ready([URL])
        case missing(String)
    }

    func audio(_ session: StoredSession) -> AudioState {
        guard let manifest = session.manifest, manifest.hasVoice else { return .none }
        let takes = manifest.voice
        if takes.allSatisfy({ $0.file == nil }) {
            return .missing("No voice audio was kept for this session.")
        }
        var urls: [URL] = []
        for take in takes {
            guard let file = take.file else { continue }
            let url = session.file(file)
            guard FileManager.default.fileExists(atPath: url.path) else {
                return .missing("The voice audio is missing: \(file) is not in the session folder.")
            }
            urls.append(url)
        }
        return .ready(urls)
    }

    static func label(_ choice: VoiceChoice) -> String {
        let model = choice.provider.voiceModels.first { $0.id == choice.model }?.name ?? choice.model
        return "\(choice.provider.name) · \(model)"
    }

    func stopTranscribing(_ id: String) {
        jobs.removeValue(forKey: id)?.cancel()
        guard transcribing.removeValue(forKey: id) != nil else { return }
        changed?()
    }

    func transcribeAgain(_ id: String) {
        guard jobs[id] == nil, let session = store.session(id), let manifest = session.manifest else { return }
        if case let .missing(reason) = audio(session) {
            notify?(HistoryNotice(text: reason, alert: true))
            return
        }
        let current: VoiceCredential
        do {
            current = try credential()
        } catch {
            notify?(HistoryNotice(text: "Transcribe again failed: \(error.localizedDescription)", action: "Open Providers",
                                  alert: true, perform: { [weak self] in self?.openProviders?() }))
            return
        }
        guard let key = current.key, !key.isEmpty else {
            notify?(HistoryNotice(text: "Transcribe again needs your \(current.choice.provider.name) key.", action: "Open Providers",
                                  alert: true, perform: { [weak self] in self?.openProviders?() }))
            return
        }
        let choice = current.choice
        transcribing[id] = choice
        changed?()
        jobs[id] = Task { [weak self] in
            let outcome: Result<SessionManifest, any Error>
            do {
                outcome = .success(try await Self.transcribe(manifest, in: session, choice: choice, key: key,
                                                             make: { self?.makeTranscriber($0, $1) }))
            } catch {
                outcome = .failure(error)
            }
            guard !Task.isCancelled, let self else { return }
            await self.finish(id, previous: manifest, outcome: outcome, choice: choice, key: key)
        }
    }

    private func finish(_ id: String, previous: SessionManifest, outcome: Result<SessionManifest, any Error>,
                        choice: VoiceChoice, key: String) async {
        let notice: HistoryNotice
        switch outcome {
        case let .success(next):
            notice = await replace(id, previous, with: next)
        case let .failure(error):
            let reason = error.localizedDescription.replacingOccurrences(of: key, with: "[key]")
            let text = "Transcribe again failed with \(choice.provider.name): \(reason)"
            if let failure = error as? EngineFailure, let status = failure.httpStatus, [401, 403].contains(status) {
                notice = HistoryNotice(text: text, action: "Open Providers", alert: true,
                                       perform: { [weak self] in self?.openProviders?() })
            } else if error is SilentTranscript || error is SessionAudioIssue {
                notice = HistoryNotice(text: error is SilentTranscript ? reason : text, alert: true)
            } else {
                notice = HistoryNotice(text: text, action: "Retry", alert: true,
                                       perform: { [weak self] in self?.transcribeAgain(id) })
            }
        }
        guard !Task.isCancelled else { return }
        jobs[id] = nil
        transcribing[id] = nil
        notify?(notice)
        changed?()
    }

    private func replace(_ id: String, _ previous: SessionManifest, with next: SessionManifest) async -> HistoryNotice {
        do {
            guard try await store.update(id, { $0.replacing(previous, with: next) }) else {
                return HistoryNotice(text: "This session changed while it was transcribing, so the new transcript was not used.",
                                     action: "Retry", alert: true, perform: { [weak self] in self?.transcribeAgain(id) })
            }
            return HistoryNotice(text: "Transcript replaced", action: "Undo", perform: { [weak self] in
                self?.restoreTranscript(id, previous, over: next)
            })
        } catch {
            return HistoryNotice(text: error.localizedDescription, alert: true)
        }
    }

    private func restoreTranscript(_ id: String, _ previous: SessionManifest, over next: SessionManifest) {
        Task { [weak self] in
            guard let self else { return }
            do {
                guard try await store.update(id, { $0.replacing(next, with: previous) }) == false else { return }
                notify?(HistoryNotice(text: "This session changed since, so the old transcript was not brought back.", alert: true))
            } catch {
                notify?(HistoryNotice(text: error.localizedDescription, alert: true))
            }
        }
    }

    struct SilentTranscript: LocalizedError {
        var errorDescription: String? { "No speech was heard in the kept audio. The transcript is unchanged." }
    }

    private static func transcribe(_ manifest: SessionManifest, in session: StoredSession, choice: VoiceChoice, key: String,
                                   make: (VoiceChoice, String) -> (any STTEngine)?) async throws -> SessionManifest {
        var next = manifest
        var spoken: [SpokenTake] = []
        var heard = false
        for (index, take) in manifest.voice.enumerated() {
            guard let file = take.file else {
                if let text = take.transcript, let kept = SpokenTake(text: text, words: nil, timing: take.timing) {
                    spoken.append(kept)
                }
                continue
            }
            let url = session.file(file)
            let samples = try await Task.detached { try SessionAudio.read(url, sampleRate: VoiceAudio.sampleRate) }.value
            guard let engine = make(choice, key) else { throw CancellationError() }
            var final: STTResult?
            for try await result in engine.transcribe(.samples(samples, sampleRate: VoiceAudio.sampleRate))
            where result.state == .final {
                final = result
            }
            try Task.checkCancellation()
            let text = final?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            next.voice[index].transcript = text
            if let result = SpokenTake(text: text, words: final?.words?.map { ($0.word, $0.start) }, timing: take.timing) {
                spoken.append(result)
                heard = true
            }
        }
        guard heard else { throw SilentTranscript() }
        let notes = SpokenNotes.block(takes: spoken, shots: manifest.shotTimes)
        next.spokenNotes = notes ?? ""
        next.copiedText = SpokenNotes.join(instructions: manifest.instructions, notes: notes)
        next.voiceProvider = choice.provider.rawValue
        next.voiceModel = choice.model
        return next
    }
}
