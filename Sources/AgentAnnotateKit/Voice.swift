import AVFoundation
import VikyEngineAppleAudio
import VikyEngineAppleCloudSTT
import VikyEngineCore
import VikyRustCore
import VikyRustRecognition

enum VoiceAudio {
    static let inputQueueSamples = 56_000
    static let sampleRate: Double = 16_000
    static let sampleNanoseconds = 1_000_000_000 / sampleRate
    static let minimumUploadSamples = Int(sampleRate / 10)
    static let faintestLevel: Float = 0.000_01
    static let silenceLimit = Duration.seconds(1)
}

struct VoiceProblem: Equatable {
    var message: String
    var opensProviders = false
    var refusedStatus: Int?

    static func classify(_ error: any Error, provider: String) -> VoiceProblem {
        if error is URLError { return VoiceProblem(message: "The network connection was lost.") }
        guard let failure = error as? EngineFailure else { return VoiceProblem(message: error.localizedDescription) }
        switch failure.httpStatus {
        case 401, 403:
            let status = failure.httpStatus ?? 401
            return VoiceProblem(message: "\(provider) refused the key: \(status).", opensProviders: true, refusedStatus: status)
        case 402:
            return VoiceProblem(message: "\(provider) says the account is out of credit: 402.", opensProviders: true)
        case 429 where failure.retryable == false:
            return VoiceProblem(message: "\(provider) says the account is out of credit: 429.", opensProviders: true)
        case 429:
            let wait = failure.retryAfterSeconds.map { ", try again in \(Int($0.rounded(.up))) seconds" } ?? ""
            return VoiceProblem(message: "\(provider) is limiting requests: 429\(wait).")
        default:
            if failure.code == "network" { return VoiceProblem(message: "The network connection was lost.") }
            if failure.code.hasSuffix("-timeout") {
                return VoiceProblem(message: "\(provider) didn’t answer in time: \(failure.message)")
            }
            return VoiceProblem(message: failure.message)
        }
    }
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
    var microphoneUndecided: () -> Bool = { false }
    var microphoneProblem: () -> String? = { nil }
    var followMicrophone: (@escaping @MainActor () -> Void) -> (@Sendable () -> Void) = { _ in {} }
    var maxTakeSeconds = SessionPolicy().maxTakeSeconds
    var soundDeadline = Duration.seconds(3)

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
        captureClock: { AppleAudioInput.captureClockNanoseconds },
        microphoneUndecided: { AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined },
        microphoneProblem: {
            do throws(EngineFailure) {
                _ = try AppleAudioInput().resolveInputDevice(.systemDefault)
                return nil
            } catch {
                return problem(error)
            }
        },
        followMicrophone: { changed in
            let input = AppleAudioInput()
            let stop = input.observeDeviceEvents { { _ in Task { @MainActor in changed() } } }
            return { withExtendedLifetime(input) { stop() } }
        })
    }

    nonisolated static func problem(_ failure: EngineFailure) -> String {
        switch failure.code {
        case BuiltInMicrophone.lidClosedFailure.code: "the MacBook’s microphone doesn’t work while the lid is closed."
        case "no-input-device": "no microphone is connected."
        default: failure.message
        }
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
        var opened: UInt64 = 0
        var pauses: [Pause] = []
        var firstSample: UInt64?
        var ending = false
        var stopRequested = false
        var cutoff: UInt64?
        var result: SpokenTake?
        var transcript: String?
        var job: Task<Void, Never>?

        var stretches: [VoiceStretch] {
            VoiceRecorder.stretches(samples, from: firstSample ?? opened, pauses: pauses)
        }
    }

    struct Pause {
        let from: UInt64
        var to: UInt64?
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
    private(set) var problem: VoiceProblem?
    private(set) var level: Float = 0
    private(set) var sendsNoSound = false
    private var heardOnlySilence = false
    private var heardSound = false
    var changed: (() -> Void)?
    var levelChanged: (() -> Void)?
    var refused: ((Provider, Int) -> Void)?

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
    private var heardAt: ContinuousClock.Instant?
    private var silenceWatch: Task<Void, Never>?
    private var soundWatch: Task<Void, Never>?
    private var changeWaiters: [CheckedContinuation<Void, Never>] = []
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []
    private var settleWaiters: [CheckedContinuation<Void, Never>] = []

    init(credential: @escaping () throws -> VoiceCredential, services: VoiceServices) {
        self.credential = credential
        self.services = services
        var policy = SessionPolicy()
        policy.retainTakeAudio = true
        policy.levelEventInterval = 0
        policy.maxTakeSeconds = 0
        self.policy = policy
    }

    var spoken: [SpokenTake] {
        takes.compactMap { $0.state == .done ? $0.result : nil }
    }

    var soundless: Bool {
        heardOnlySilence && takes.isEmpty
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

    var takeFailure: String? {
        for take in takes { if case let .failed(text) = take.state { return text } }
        return nil
    }

    var failure: String? {
        for take in takes { if case let .failed(text) = take.state { return text } }
        return inputFailure
    }

    func set(_ next: Mode) {
        guard !closed, next != mode else { return }
        let gateWasOpen = mode == .recording
        mode = next
        if next == .recording { watchForSound() } else { hush() }
        if next == .recording, inputFailure != nil {
            inputFailure = nil
            changed?()
        }
        if let live, !live.ending, gateWasOpen != (next == .recording) {
            if next == .recording { live.paused = true }
            let clicked = services.captureClock()
            if next != .recording {
                live.pauses.append(Pause(from: clicked))
            } else if let last = live.pauses.indices.last {
                live.pauses[last].to = clicked
            }
            let applied = engine?.input.setPaused(next != .recording) ?? false
            if !applied, opening, next != .recording, live.cutoff == nil { live.cutoff = clicked }
        }
        if next == .stopped { live?.ending = true }
        wake()
        guard driver == nil else { return }
        driver = Task { [weak self] in await self?.drive() }
    }

    func allow() {
        guard !closed else { return }
        disabled = false
        notice = nil
        inputFailure = nil
        if eventsEnded, let dead = engine {
            engine = nil
            eventsEnded = false
            started = []
            terminals = [:]
            pump = nil
            Task { await dead.session.shutdown() }
        }
        missing = nil
        heardSound = false
        stopWatchingForSound()
        wake()
        changed?()
    }

    func retry() {
        guard !closed else { return }
        problem = nil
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

    func collected() async {
        while !closed, live != nil {
            await withCheckedContinuation { idleWaiters.append($0) }
        }
    }

    nonisolated static func stretches(_ samples: [Float], from first: UInt64, pauses: [Pause]) -> [VoiceStretch] {
        let nanoseconds = VoiceAudio.sampleNanoseconds
        var stretches: [VoiceStretch] = []
        var start = first
        var offset = 0
        for pause in pauses {
            guard let resumed = pause.to, resumed > start else { continue }
            if pause.from > start {
                let end = min(samples.count, offset + Int((Double(pause.from - start) / nanoseconds).rounded()))
                if end > offset { stretches.append(VoiceStretch(start: start, samples: samples[offset..<end])) }
                offset = end
            }
            start = resumed
        }
        if offset < samples.count { stretches.append(VoiceStretch(start: start, samples: samples[offset...])) }
        return stretches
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
        silenceWatch?.cancel()
        soundWatch?.cancel()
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
                if take.ending, !take.stopRequested, let engine {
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
        if let problem = services.microphoneProblem() {
            stopVoice("Voice is off: \(problem)")
            return
        }
        if engine == nil {
            guard await prepare() else { return }
        }
        guard let engine, !closed, mode == .recording else { return }
        let take = Take()
        take.opened = services.captureClock()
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
        if take.cutoff != nil || take.ending {
            take.stopRequested = true
            await engine.session.send(.stopTurn)
        } else if mode != .recording {
            _ = engine.input.setPaused(true)
        }
        watchForSound()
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
        stopWatchingForSound()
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
        take.firstSample = timing.firstSampleNanoseconds
        if !take.paused {
            take.timing = TakeTiming(firstSample: timing.firstSampleNanoseconds,
                                     observedOffset: timing.maximumObservedOffsetNanoseconds)
        }
        if case let .failed(failed) = terminal {
            inputFailure = "Voice recording failed: \(redact(failed, key: usedKey))"
            keep(audio ?? [], in: take)
        } else {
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
            guard samples.contains(where: { $0 != 0 }) else {
                heardOnlySilence = true
                takes.removeAll { $0 === take }
                return
            }
            take.samples = samples
            let parts = parts(of: take)
            if let index = takes.firstIndex(where: { $0 === take }) { takes.replaceSubrange(index...index, with: parts) }
            for part in parts { transcribe(part) }
        }
    }

    private func parts(of take: Take) -> [Take] {
        let samples = take.samples
        let ranges = Self.split(samples.count, limit: Int(services.maxTakeSeconds * VoiceAudio.sampleRate)) {
            Self.loudness(samples[$0])
        }
        guard ranges.count > 1 else { return [take] }
        let stretches = take.stretches
        let offset = take.paused ? Self.drift(stretches, pauses: take.pauses) : take.timing.observedOffset
        return ranges.map { range in
            let part = Take()
            part.samples = Array(samples[range])
            let first = Self.moment(range.lowerBound, in: stretches)
            part.firstSample = first
            part.pauses = take.pauses.filter { ($0.to ?? .max) > first }
            if take.firstSample != nil, part.stretches.count == 1 { part.timing = TakeTiming(firstSample: first, observedOffset: offset) }
            return part
        }
    }

    nonisolated static func split(_ count: Int, limit: Int, loudness: (Range<Int>) -> Float) -> [Range<Int>] {
        let block = VoiceAudio.minimumUploadSamples
        var ranges: [Range<Int>] = []
        var start = 0
        while count - start > limit {
            let latest = min(start + limit, count - block)
            let quietest = stride(from: latest - block / 2, through: latest - limit / 30, by: -block / 2)
                .min { loudness($0 - block / 2..<$0 + block / 2) < loudness($1 - block / 2..<$1 + block / 2) }
            let cut = quietest ?? latest
            ranges.append(start..<cut)
            start = cut
        }
        return ranges + [start..<count]
    }

    nonisolated static func loudness(_ samples: ArraySlice<Float>) -> Float {
        samples.reduce(0) { $0 + $1 * $1 }
    }

    private static func moment(_ index: Int, in stretches: [VoiceStretch]) -> UInt64 {
        guard let stretch = stretches.last(where: { $0.samples.startIndex <= index }) else {
            preconditionFailure("The first stretch starts at the first sample")
        }
        return stretch.start + UInt64((Double(index - stretch.samples.startIndex) * VoiceAudio.sampleNanoseconds).rounded())
    }

    private static func drift(_ stretches: [VoiceStretch], pauses: [Pause]) -> UInt64? {
        guard let end = pauses.last, end.to == nil, let last = stretches.last else { return nil }
        let reached = last.start + UInt64((Double(last.samples.count) * VoiceAudio.sampleNanoseconds).rounded())
        return max(reached, end.from) - min(reached, end.from)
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
            var failure: (any Error)?
            do {
                for try await result in engine.transcribe(.samples(samples, sampleRate: VoiceAudio.sampleRate))
                where result.state == .final {
                    final = result
                }
            } catch {
                failure = error
            }
            guard !Task.isCancelled, let self, let take, !self.closed else { return }
            if let failure {
                var problem = VoiceProblem.classify(failure, provider: current.choice.provider.name)
                problem.message = self.redact(problem.message, key: key)
                self.problem = problem
                if let status = problem.refusedStatus { self.refused?(current.choice.provider, status) }
                take.state = .failed("Transcription failed: \(self.redact(failure.localizedDescription, key: key))")
            } else {
                take.transcript = final?.text ?? ""
                take.result = final.flatMap {
                    SpokenTake(text: $0.text, words: $0.words, timing: timing)
                }
                take.state = .done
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
        case .inputDeviceEvent:
            guard let live, !live.ending, let problem = services.microphoneProblem() else { return }
            live.ending = true
            stopVoice("Voice is off: \(problem)")
        case let .audioLevel(rms, _, .capture):
            hear(rms)
            return
        default:
            break
        }
        wake()
    }

    private func hear(_ rms: Float) {
        guard mode == .recording else { return }
        if rms > 0 {
            heardAt = .now
            heardSound = true
            stopWatchingForSound()
            watchForSilence()
        }
        guard heardAt != nil else { return }
        level = max(rms, VoiceAudio.faintestLevel)
        levelChanged?()
    }

    private func watchForSound() {
        guard mode == .recording, live != nil, !heardSound, soundWatch == nil else { return }
        let deadline = services.soundDeadline
        soundWatch = Task { [weak self] in
            do { try await Task.sleep(for: deadline) } catch { return }
            self?.sendsNoSound = true
            self?.changed?()
        }
    }

    private func stopWatchingForSound() {
        soundWatch?.cancel()
        soundWatch = nil
        guard sendsNoSound else { return }
        sendsNoSound = false
        changed?()
    }

    private func hush() {
        stopWatchingForSound()
        heardAt = nil
        guard level > 0 else { return }
        level = 0
        levelChanged?()
    }

    private func watchForSilence() {
        guard silenceWatch == nil else { return }
        silenceWatch = Task { [weak self] in
            while let due = self?.heardAt?.advanced(by: VoiceAudio.silenceLimit), due > .now {
                do { try await Task.sleep(until: due, clock: .continuous) } catch { return }
            }
            self?.silenceWatch = nil
            self?.hush()
        }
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
