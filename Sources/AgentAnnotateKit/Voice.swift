import AVFoundation
import VikyEngineAppleAudio
import VikyEngineAppleCloudSTT
import VikyEngineCore
import VikyRustCore
import VikyRustRecognition

enum VoiceAudio {
    static let inputQueueSamples = 56_000
    static let sampleRate: Double = 16_000
    static let minimumUploadSamples = Int(sampleRate / 10)
}

struct VoiceCredential {
    var choice: VoiceChoice
    var key: String?
}

@MainActor
struct VoiceServices {
    var microphoneAccess: () async -> Bool
    var makeInput: () throws -> LeasedAudioInput
    var makeTranscriber: (VoiceChoice, String) -> any STTEngine
    var captureClock: () -> UInt64
    var maxTakeSeconds = SessionPolicy().maxTakeSeconds

    static var live: VoiceServices {
        VoiceServices(
        microphoneAccess: {
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .authorized: true
            case .notDetermined: await AVCaptureDevice.requestAccess(for: .audio)
            default: false
            }
        },
        makeInput: {
            try LeasedAudioInput(arbiter: InputArbiter(), source: InputPacketSource(AppleAudioInput()),
                                 capacitySamples: VoiceAudio.inputQueueSamples)
        },
        makeTranscriber: { $0.provider.transcriber(model: $0.model, apiKey: $1) },
        captureClock: { AppleAudioInput.captureClockNanoseconds })
    }
}

@MainActor
final class VoiceRecorder {
    enum Mode {
        case recording, paused, stopped
    }

    enum TakeState: Equatable {
        case recording, transcribing, done
        case failed(String)
    }

    final class Take {
        var turn: TurnID?
        var state = TakeState.recording
        var samples: [Float] = []
        var timing = TakeTiming()
        var paused = false
        var stopRequested = false
        var cutoff: UInt64?
        var result: SpokenTake?
        var job: Task<Void, Never>?
    }

    private enum Terminal {
        case ended
        case failed(String)
    }

    private(set) var takes: [Take] = []
    private(set) var notice: String?
    private(set) var inputFailure: String?
    private(set) var disabled = false
    private(set) var closing: Task<Void, Never>?
    var changed: (() -> Void)?

    private let credential: () throws -> VoiceCredential
    private let services: VoiceServices
    private let policy: SessionPolicy
    private var engine: (session: RustSession, input: LeasedAudioInput)?
    private var mode = Mode.stopped
    private var live: Take?
    private var opening = false
    private var driver: Task<Void, Never>?
    private var idle = false
    private var pump: Task<Void, Never>?
    private var closed = false
    private var eventsEnded = false
    private var started: [TurnID] = []
    private var terminals: [TurnID: Terminal] = [:]
    private var missing: String?
    private var usedKey = ""
    private var changeWaiters: [CheckedContinuation<Void, Never>] = []
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []
    private var settleWaiters: [CheckedContinuation<Void, Never>] = []

    init(credential: @escaping () throws -> VoiceCredential, services: VoiceServices) {
        self.credential = credential
        self.services = services
        var policy = SessionPolicy()
        policy.retainTakeAudio = true
        policy.maxTakeSeconds = services.maxTakeSeconds
        self.policy = policy
    }

    var spoken: [SpokenTake] {
        takes.compactMap { $0.state == .done ? $0.result : nil }
    }

    var isPending: Bool {
        live != nil || takes.contains { $0.state == .transcribing }
    }

    var canRetry: Bool {
        takes.contains { take in
            if case .failed = take.state { return !take.samples.isEmpty }
            return false
        }
    }

    var failure: String? {
        for take in takes { if case let .failed(text) = take.state { return text } }
        return inputFailure
    }

    func set(_ next: Mode) {
        guard !closed, next != mode else { return }
        let gateWasOpen = mode == .recording
        mode = next
        if next == .recording, inputFailure != nil {
            inputFailure = nil
            changed?()
        }
        if let live, gateWasOpen != (next == .recording) {
            if next == .recording { live.paused = true }
            let clicked = services.captureClock()
            let applied = engine?.input.setPaused(next != .recording) ?? false
            if !applied, opening, next != .recording, live.cutoff == nil { live.cutoff = clicked }
        }
        wake()
        guard driver == nil else { return }
        driver = Task { [weak self] in await self?.drive() }
    }

    func retry() {
        guard !closed else { return }
        for take in takes {
            if case .failed = take.state, !take.samples.isEmpty { transcribe(take) }
        }
        wake()
        changed?()
    }

    func credentialChanged() {
        guard !closed else { return }
        for take in takes where take.state == .transcribing { transcribe(take) }
        wake()
        changed?()
    }

    func flushed() async {
        while driver != nil, !idle, !closed {
            await withCheckedContinuation { idleWaiters.append($0) }
        }
    }

    func settled() async {
        while !closed, isPending {
            await withCheckedContinuation { settleWaiters.append($0) }
        }
    }

    func close() {
        guard !closed else { return }
        closed = true
        mode = .stopped
        for take in takes {
            take.job?.cancel()
            take.samples = []
        }
        takes = []
        live = nil
        let driver = driver
        let pump = pump
        wake()
        closing = Task { [self] in
            await driver?.value
            if let engine {
                self.engine = nil
                await engine.session.send(.cancelTurn(reason: .user))
                await engine.session.shutdown()
            }
            pump?.cancel()
        }
    }

    private func drive() async {
        while !closed {
            if let take = live {
                guard let turn = take.turn else { preconditionFailure("A live take has its turn once started") }
                if let terminal = terminals.removeValue(forKey: turn) {
                    await collect(take, turn: turn, terminal: terminal)
                    continue
                }
                if eventsEnded {
                    live = nil
                    take.state = .failed("Voice recording stopped unexpectedly.")
                    stopVoice("Voice is off: the engine stopped unexpectedly.")
                    continue
                }
                if mode == .stopped, !take.stopRequested, let engine {
                    take.stopRequested = true
                    await engine.session.send(.stopTurn)
                    continue
                }
            } else if mode == .recording, !disabled, inputFailure == nil {
                await startTake()
                continue
            }
            await waitForChange()
        }
    }

    private func startTake() async {
        if engine == nil {
            guard await prepare() else { return }
        }
        guard let engine, !closed, mode == .recording else { return }
        let take = Take()
        live = take
        takes.append(take)
        opening = true
        changed?()
        let seen = started.count
        await engine.session.send(.startTurn(origin: .human, transcribe: false))
        await waitForEvent { started.count > seen || missing != nil }
        opening = false
        guard !closed else { return }
        guard started.count > seen else {
            live = nil
            takes.removeAll { $0 === take }
            stopVoice(missing.map { "Voice is off: the engine is missing \($0)." }
                      ?? "Voice is off: the engine stopped unexpectedly.")
            return
        }
        take.turn = started[seen]
        if take.cutoff != nil {
            take.stopRequested = true
            await engine.session.send(.stopTurn)
        } else if mode != .recording {
            _ = engine.input.setPaused(true)
        }
        changed?()
    }

    private func prepare() async -> Bool {
        guard await services.microphoneAccess() else {
            stopVoice("Voice is off: microphone access is denied.")
            return false
        }
        guard !closed, mode == .recording else { return false }
        do {
            let input = try services.makeInput()
            let session = try RustSession(modules: EngineModules(audio: input), policy: policy)
            let events = await session.events()
            guard !closed else {
                await session.shutdown()
                return false
            }
            engine = (session, input)
            pump = Task { [weak self] in
                for await event in events { self?.receive(event) }
                self?.eventsEnded = true
                self?.wake()
            }
            return true
        } catch {
            stopVoice("Voice is off: \(redact(error.localizedDescription, key: usedKey))")
            return false
        }
    }

    private func stopVoice(_ reason: String) {
        disabled = true
        notice = reason
        changed?()
    }

    private func collect(_ take: Take, turn: TurnID, terminal: Terminal) async {
        guard let engine else { return }
        let samples = await engine.session.takeAudio(for: turn)
        let timing = engine.input.captureTiming
        live = nil
        guard !closed else { return }
        let kept = take.cutoff.map { cutoff in timing.firstSampleNanoseconds.map { $0 < cutoff } ?? false } ?? true
        let audio = kept ? samples : []
        if !take.paused {
            take.timing = TakeTiming(firstSample: timing.firstSampleNanoseconds,
                                     observedOffset: timing.maximumObservedOffsetNanoseconds)
        }
        if case let .failed(failed) = terminal {
            inputFailure = "Voice recording failed: \(redact(failed, key: usedKey))"
            keep(audio ?? [], in: take)
        } else {
            if !take.stopRequested {
                notice = "Voice take reached the \(Int(policy.maxTakeSeconds))-second limit. Recording continues in a new take."
            }
            if let audio {
                keep(audio, in: take)
            } else {
                take.state = .failed("Voice audio for a take was lost before transcription.")
            }
        }
        changed?()
    }

    private func keep(_ samples: [Float], in take: Take) {
        if samples.count < VoiceAudio.minimumUploadSamples {
            takes.removeAll { $0 === take }
        } else {
            take.samples = samples
            transcribe(take)
        }
    }

    private func transcribe(_ take: Take) {
        take.job?.cancel()
        take.job = nil
        let current: VoiceCredential
        do {
            current = try credential()
        } catch {
            take.state = .failed("Transcription failed: \(error.localizedDescription)")
            return
        }
        guard let key = current.key, !key.isEmpty else {
            take.state = .failed("Transcription failed: no \(current.choice.provider.name) key is saved.")
            return
        }
        usedKey = key
        take.state = .transcribing
        let samples = take.samples
        let timing = take.timing
        let engine = services.makeTranscriber(current.choice, key)
        take.job = Task { [weak self, weak take] in
            var final: STTResult?
            var failure: String?
            do {
                for try await result in engine.transcribe(.samples(samples, sampleRate: VoiceAudio.sampleRate))
                where result.state == .final {
                    final = result
                }
            } catch {
                failure = error.localizedDescription
            }
            guard !Task.isCancelled, let self, let take, !self.closed else { return }
            if let failure {
                take.state = .failed("Transcription failed: \(self.redact(failure, key: key))")
            } else {
                take.result = final.flatMap {
                    SpokenTake(text: $0.text, words: $0.words?.map { ($0.word, $0.start) }, timing: timing)
                }
                take.state = .done
                take.samples = []
            }
            self.wake()
            self.changed?()
        }
    }

    private func receive(_ event: EngineEvent) {
        guard !closed else { return }
        switch event {
        case let .turnStarted(turn, _):
            started.append(turn)
        case let .turnCompleted(turn, _, _), let .turnCancelled(turn, _, _):
            terminals[turn] = .ended
        case let .turnFailed(turn, failure, _):
            terminals[turn] = .failed(failure.message)
        case let .capabilityMissing(module, command):
            missing = "\(module.rawValue) for \(command)"
        default:
            break
        }
        wake()
    }

    private func waitForEvent(_ ready: () -> Bool) async {
        while !ready(), !closed, !eventsEnded {
            await withCheckedContinuation { changeWaiters.append($0) }
        }
    }

    private func waitForChange() async {
        idle = true
        let waiting = idleWaiters + (isPending ? [] : settleWaiters)
        idleWaiters = []
        if !isPending { settleWaiters = [] }
        for waiter in waiting { waiter.resume() }
        await withCheckedContinuation { changeWaiters.append($0) }
        idle = false
    }

    private func wake() {
        var waiting = changeWaiters
        changeWaiters = []
        if closed || !isPending {
            waiting += settleWaiters
            settleWaiters = []
        }
        if closed {
            waiting += idleWaiters
            idleWaiters = []
        }
        for waiter in waiting { waiter.resume() }
    }

    private func redact(_ text: String, key: String) -> String {
        key.isEmpty ? text : text.replacingOccurrences(of: key, with: "[key]")
    }
}
