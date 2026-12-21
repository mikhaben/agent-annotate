@testable import AgentAnnotateKit
import AppKit
import Security
import Synchronization
import VikyEngineAppleAudio
import VikyEngineCore
import VikyRustCore

struct VoiceFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

let fixtureKey = "sk-fixture-4c1d9e"
private let packetSamples = 1_600
private let sampleNanoseconds: UInt64 = 62_500

func speech(_ seconds: Double, frequency: Double) -> [Float] {
    (0..<Int(seconds * 16_000)).map { Float(sin(Double($0) * frequency)) * 0.5 }
}

final class ScriptedMicrophone: Sendable {
    private struct State {
        var takes: [(samples: [Float], base: UInt64)]
        var attempts = 0
        var opened = 0
        var live: InputPacketSource.Packets.Continuation?
        var nextSample: Int64 = 0
        var base: UInt64 = 0
        var holdingOpen = false
        var openWaiters: [CheckedContinuation<Void, Never>] = []
        var refusesOpen = false
        var failsOnStop = false
        var failsAfterOpen = false
        var holdingStop = false
        var stopRequests = 0
        var stopWaiters: [CheckedContinuation<Void, Never>] = []
        var observer: AudioDeviceEventRecipient?
    }

    private let state: Mutex<State>

    init(takes: [(samples: [Float], base: UInt64)]) {
        state = Mutex(State(takes: takes))
    }

    var attempts: Int { state.withLock { $0.attempts } }
    var opened: Int { state.withLock { $0.opened } }
    var isOpen: Bool { state.withLock { $0.live != nil } }
    var stopRequests: Int { state.withLock { $0.stopRequests } }
    var now: UInt64 { state.withLock { $0.base + UInt64($0.nextSample) * sampleNanoseconds } }

    func holdOpen() { state.withLock { $0.holdingOpen = true } }
    func refuseOpens() { state.withLock { $0.refusesOpen = true } }
    func failOnStop() { state.withLock { $0.failsOnStop = true } }
    func failAfterOpen() { state.withLock { $0.failsAfterOpen = true } }
    func holdStop() { state.withLock { $0.holdingStop = true } }

    func releaseStop() {
        let waiting = state.withLock { state in
            state.holdingStop = false
            defer { state.stopWaiters = [] }
            return state.stopWaiters
        }
        for waiter in waiting { waiter.resume() }
    }

    func releaseOpen() {
        let waiting = state.withLock { state in
            state.holdingOpen = false
            defer { state.openWaiters = [] }
            return state.openWaiters
        }
        for waiter in waiting { waiter.resume() }
    }

    func speak(_ samples: [Float]) {
        state.withLock { state in
            guard let live = state.live else { return }
            yield(samples, into: live, state: &state)
        }
    }

    func report(_ event: AudioDeviceEvent) {
        state.withLock { $0.observer }?()?(event)
    }

    func disconnect() {
        state.withLock { $0.live.take() }?.finish(throwing: Self.failure("the scripted microphone disconnected"))
    }

    func makeSource() -> InputPacketSource {
        InputPacketSource(
            devices: { () async throws(EngineFailure) in [] },
            observeDevices: { recipient in
                self.state.withLock { $0.observer = recipient }
                return { self.state.withLock { $0.observer = nil } }
            },
            route: { _ throws(EngineFailure) in
                InputPacketSource.Route(deviceUID: "scripted") { _ throws(EngineFailure) in try await self.open() }
            },
            select: { _ in },
            stop: {
                await withCheckedContinuation { (gate: CheckedContinuation<Void, Never>) in
                    let ready = self.state.withLock { state in
                        state.stopRequests += 1
                        if state.holdingStop { state.stopWaiters.append(gate) }
                        return !state.holdingStop
                    }
                    if ready { gate.resume() }
                }
                let (live, fails) = self.state.withLock { ($0.live.take(), $0.failsOnStop) }
                if fails { live?.finish(throwing: Self.failure("the scripted microphone failed while stopping")) }
                else { live?.finish() }
            },
            now: { self.now })
    }

    private static func failure(_ message: String) -> EngineFailure {
        EngineFailure(module: .audioInput, kind: .recoverable, code: "scripted-input", message: message)
    }

    private func open() async throws(EngineFailure) -> InputPacketSource.Packets {
        await withCheckedContinuation { (gate: CheckedContinuation<Void, Never>) in
            let ready = state.withLock { state in
                state.attempts += 1
                if state.holdingOpen { state.openWaiters.append(gate) }
                return !state.holdingOpen
            }
            if ready { gate.resume() }
        }
        if state.withLock({ $0.refusesOpen }) { throw Self.failure("the scripted microphone refused to open") }
        let (stream, continuation) = InputPacketSource.Packets.makeStream()
        state.withLock { state in
            let take: (samples: [Float], base: UInt64) = state.takes.indices.contains(state.opened) ? state.takes[state.opened] : ([], 0)
            state.opened += 1
            state.live = continuation
            state.nextSample = 0
            state.base = take.base
            yield(take.samples, into: continuation, state: &state)
            if state.failsAfterOpen {
                state.live = nil
                continuation.finish(throwing: Self.failure("the scripted microphone disconnected"))
            }
        }
        return stream
    }

    private func yield(_ samples: [Float], into live: InputPacketSource.Packets.Continuation, state: inout State) {
        for start in stride(from: 0, to: samples.count, by: packetSamples) {
            let position = state.nextSample + Int64(start)
            live.yield(TimestampedInputPacket(
                samples: Array(samples[start..<min(start + packetSamples, samples.count)]),
                startSample: position, captureNanoseconds: state.base + UInt64(position) * sampleNanoseconds,
                graphEpoch: 1, deviceUID: "scripted"))
        }
        state.nextSample += Int64(samples.count)
    }
}

final class TranscriptScript: Sendable {
    enum Reply: Sendable {
        case text(String)
        case words([WordTiming])
        case failure(String)
        case engine(EngineFailure)
    }

    private struct State {
        var replies: [Reply]
        var received: [[Float]] = []
        var holding = false
        var waiting: [CheckedContinuation<Void, Never>] = []
    }

    private let state: Mutex<State>

    init(_ replies: [Reply]) { state = Mutex(State(replies: replies)) }

    var received: [[Float]] { state.withLock { $0.received } }

    func hold() { state.withLock { $0.holding = true } }

    func release() {
        let waiting = state.withLock { state in
            state.holding = false
            defer { state.waiting = [] }
            return state.waiting
        }
        for waiter in waiting { waiter.resume() }
    }

    func answer(_ samples: [Float]) async -> Reply {
        await withCheckedContinuation { (gate: CheckedContinuation<Void, Never>) in
            let ready = state.withLock { state in
                state.received.append(samples)
                if state.holding { state.waiting.append(gate) }
                return !state.holding
            }
            if ready { gate.resume() }
        }
        return state.withLock { $0.replies.isEmpty ? .text("") : $0.replies.removeFirst() }
    }
}

struct ScriptedTranscriber: STTEngine {
    let script: TranscriptScript
    let id = ModuleID(rawValue: "scripted")
    let capabilities = STTCapabilities(streaming: false, wantsSampleRate: 16_000)

    func isAvailable() async -> Bool { true }
    func prepare() async throws(EngineFailure) {}

    func transcribe(_ audio: STTAudioSource) -> AsyncThrowingStream<STTResult, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                guard case let .samples(samples, _) = audio else {
                    continuation.finish(throwing: VoiceFailure(message: "expected a complete take"))
                    return
                }
                switch await script.answer(samples) {
                case let .text(text):
                    continuation.yield(STTResult(text: text, state: .final))
                    continuation.finish()
                case let .words(words):
                    continuation.yield(STTResult(text: words.map(\.word).joined(separator: " "), state: .final,
                                                 words: words))
                    continuation.finish()
                case let .failure(message):
                    continuation.finish(throwing: EngineFailure(module: .stt, kind: .recoverable, code: "stt-auth",
                                                                message: message))
                case let .engine(failure):
                    continuation.finish(throwing: failure)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

final class MemoryKeys: KeyStore {
    var stored: [Provider: String] = [:]
    var refusesRemoval = false
    private(set) var reads = 0
    var key: String? {
        get { stored[.openai] }
        set { stored[.openai] = newValue }
    }
    init(_ key: String?) { stored[.openai] = key }
    func read(_ provider: Provider) throws -> String? {
        reads += 1
        return stored[provider]
    }
    func save(_ key: String, for provider: Provider) throws { stored[provider] = key }
    func remove(_ provider: Provider) throws {
        if refusesRemoval { throw KeychainIssue(status: errSecInteractionNotAllowed, provider: provider) }
        stored[provider] = nil
    }
}

@MainActor
final class FakeHotKeys: HotKeys {
    var accepts = true
    var refused: Set<Command> = []
    private(set) var live: [Command: KeyCombo] = [:]
    private var pressed: [Command: () -> Void] = [:]

    var registered: KeyCombo? { live[.open] }

    func register(_ combo: KeyCombo, for command: Command, pressed: @escaping () -> Void) -> Bool {
        guard accepts, !refused.contains(command) else { return false }
        live[command] = combo
        self.pressed[command] = pressed
        return true
    }

    func unregister() {
        live = [:]
        pressed = [:]
    }

    func press(_ command: Command) { pressed[command]?() }
}

@MainActor
final class VoiceRig {
    let microphone: ScriptedMicrophone
    let script: TranscriptScript
    let keys: MemoryKeys
    let pasteboard = NSPasteboard.withUniqueName()
    let defaults: UserDefaults
    let suite = "agent-annotate-fixture-\(UUID().uuidString)"
    var access = true
    var lidClosed = false
    private(set) var lidWatchers: [Int: @MainActor () -> Void] = [:]
    private var lidWatches = 0
    var screenAccess = true
    var windows: [WindowChoice] = []
    var targetFrame: ((CaptureTarget) throws -> CGRect)?
    var screenRequests = 0
    var spaceIsDown = false
    var quitAsked: (() -> Void)?
    var copying: (() -> Void)?
    var opened: [URL] = []
    let archive = RecordedArchive()
    var accessibility = false
    var clickElsewhere: (@MainActor () -> Void)?
    var typingInFrontApp = false
    var frontmost: PasteTarget? = PasteTarget(pid: 4242, name: "Notes")
    var pasteOutcome = PasteOutcome.pasted
    var pastes: [PasteTarget] = []
    var quitChoice = QuitChoice.cancel
    var quitQuestions: [String] = []
    var refusesClipboard = false
    let refusingBoard = RefusingPasteboard.withUniqueName()
    var store: SessionStore?
    var revealed: [URL] = []
    var holdingAccess = false
    var accessRequests = 0
    var inputs = 0
    var transcribers = 0
    var usedKeys: [String] = []
    var choices: [VoiceChoice] = []
    var microphoneDenied = false
    var clock: UInt64 = 0
    var maxTakeSeconds: Double?
    var soundDeadline = Duration.seconds(600)
    var transcriber: ((String) -> any STTEngine)?
    var verify: (Provider, String) -> KeyCheck = { _, _ in .valid }
    var holdingVerification = false
    var holdingShots = false
    var inDock = false
    let hotKeys = FakeHotKeys()
    var textRequests: [URLRequest] = []
    var textCancelled = 0
    var holdingText = false
    var textReply: (URLRequest) -> (status: Int, body: Data) = { request in
        (200, VoiceRig.chat("Transformed " + VoiceRig.userText(request)))
    }
    private var textWaiters: [CheckedContinuation<Void, Never>] = []
    private var accessWaiters: [CheckedContinuation<Void, Never>] = []
    private var verifyWaiters: [CheckedContinuation<Void, Never>] = []
    private var shotWaiters: [CheckedContinuation<Void, Never>] = []

    init(takes: [(samples: [Float], base: UInt64)] = [], replies: [TranscriptScript.Reply] = [],
         key: String? = fixtureKey) throws {
        microphone = ScriptedMicrophone(takes: takes)
        script = TranscriptScript(replies)
        keys = MemoryKeys(key)
        guard let defaults = UserDefaults(suiteName: suite) else {
            throw VoiceFailure(message: "Could not create isolated defaults")
        }
        self.defaults = defaults
    }

    func finish() {
        defaults.removePersistentDomain(forName: suite)
        pasteboard.releaseGlobally()
        refusingBoard.releaseGlobally()
    }

    func grantAccess() {
        holdingAccess = false
        resume(&accessWaiters)
    }

    func releaseVerification() {
        holdingVerification = false
        resume(&verifyWaiters)
    }

    func releaseText() {
        holdingText = false
        resume(&textWaiters)
    }

    func answer(_ request: URLRequest) async throws -> (Data, URLResponse) {
        textRequests.append(request)
        if holdingText { await withCheckedContinuation { textWaiters.append($0) } }
        if Task.isCancelled {
            textCancelled += 1
            throw CancellationError()
        }
        let reply = textReply(request)
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: nil, headerFields: nil) else {
            throw VoiceFailure(message: "Could not make a synthetic HTTP response")
        }
        return (reply.body, response)
    }

    static func chat(_ content: String, finish: String = "stop") -> Data {
        let body: [String: Any] = ["choices": [["message": ["role": "assistant", "content": content],
                                                "finish_reason": finish]]]
        return (try? JSONSerialization.data(withJSONObject: body)) ?? Data()
    }

    static func error(_ message: String) -> Data {
        (try? JSONSerialization.data(withJSONObject: ["error": ["message": message]])) ?? Data()
    }

    static func messages(_ request: URLRequest) -> [[String: Any]] {
        guard let body = request.httpBody,
              let root = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { return [] }
        return root["messages"] as? [[String: Any]] ?? []
    }

    static func userText(_ request: URLRequest) -> String {
        messages(request).last?["content"] as? String ?? ""
    }

    static func systemText(_ request: URLRequest) -> String {
        messages(request).first?["content"] as? String ?? ""
    }

    static func bearer(_ request: URLRequest) -> String? {
        request.value(forHTTPHeaderField: "Authorization")?.replacingOccurrences(of: "Bearer ", with: "")
    }

    var isHoldingShot: Bool { !shotWaiters.isEmpty }

    func releaseShots() {
        holdingShots = false
        resume(&shotWaiters)
    }

    private func resume(_ waiters: inout [CheckedContinuation<Void, Never>]) {
        let waiting = waiters
        waiters = []
        for waiter in waiting { waiter.resume() }
    }

    func moveLid(closed: Bool) {
        lidClosed = closed
        microphone.report(closed ? .deviceLost(AudioDevice(id: "scripted", name: "Scripted")) : .devicesChanged)
        for changed in lidWatchers.values { changed() }
    }

    func app(voice: Bool?, presentDock: @escaping (OverlayPanel, Bool) -> Void = { _, _ in }) -> AnnotateApp {
        if let voice { defaults.set(voice, forKey: AnnotateApp.voiceDefaultsKey) }
        var services = VoiceServices(
            microphoneAccess: { [unowned self] in
                accessRequests += 1
                if holdingAccess { await withCheckedContinuation { accessWaiters.append($0) } }
                return access
            },
            makeInput: { [unowned self] in
                inputs += 1
                return try LeasedAudioInput(arbiter: InputArbiter(), source: microphone.makeSource(),
                                            capacitySamples: VoiceAudio.inputQueueSamples)
            },
            makeTranscriber: { [unowned self] choice, key in
                transcribers += 1
                usedKeys.append(key)
                choices.append(choice)
                return transcriber?(key) ?? ScriptedTranscriber(script: script)
            },
            captureClock: { [microphone] in microphone.now },
            microphoneProblem: { [unowned self] in
                lidClosed ? VoiceServices.problem(BuiltInMicrophone.lidClosedFailure) : nil
            },
            followMicrophone: { [unowned self] changed in
                lidWatches += 1
                let id = lidWatches
                lidWatchers[id] = changed
                return { [weak self] in MainActor.assumeIsolated { self?.lidWatchers[id] = nil } }
            })
        if let maxTakeSeconds { services.maxTakeSeconds = maxTakeSeconds }
        services.soundDeadline = soundDeadline
        let environment = AppEnvironment(keys: keys, verify: { [unowned self] provider, key in
            if holdingVerification { await withCheckedContinuation { verifyWaiters.append($0) } }
            return verify(provider, key)
        }, sendText: { [weak self] request in
            guard let self else { throw CancellationError() }
            return try await self.answer(request)
        }, services: services, defaults: defaults, presentWindow: { _ in },
        showInDock: { [weak self] in self?.inDock = $0 }, windows: { [unowned self] in windows },
           targetFrame: { [unowned self] target in
               if let targetFrame { return try targetFrame(target) }
               switch target {
               case let .display(_, region): return region ?? CGRect(x: 0, y: 0, width: 800, height: 600)
               case let .window(id, _):
                   guard let window = windows.first(where: { $0.id == id }) else { throw CaptureIssue.targetLost }
                   return window.frame
               }
           }, screenAccess: { [unowned self] in screenAccess },
           requestScreenAccess: { [unowned self] in
               screenRequests += 1
               return false
           }, spaceIsDown: { [unowned self] in spaceIsDown },
           microphoneDenied: { [unowned self] in microphoneDenied }, openURL: { [unowned self] in opened.append($0) },
           accessibilityTrusted: { [unowned self] in accessibility }, frontmostApp: { [unowned self] in frontmost },
           pasteBack: { [unowned self] target in
               pastes.append(target)
               return pasteOutcome
           }, askQuit: { [unowned self] message, detail in
               quitQuestions.append(message + " " + detail)
               quitAsked?()
               return quitChoice
           }, hotKeys: hotKeys, archive: store ?? archive,
           reveal: { [unowned self] in revealed += $0 },
           clicksElsewhere: { [unowned self] clicked in
               clickElsewhere = clicked
               return { [weak self] in self?.clickElsewhere = nil }
           }, typingInFrontApp: { [unowned self] in typingInFrontApp })
        return AnnotateApp(pasteboard: { [unowned self] in
                               copying?()
                               return refusesClipboard ? refusingBoard : pasteboard
                           },
                           presentDock: presentDock, environment: environment)
    }

    func session(at origin: CGPoint = .zero) throws -> CaptureSession {
        let bounds = CGRect(origin: origin, size: CGSize(width: 40, height: 40))
        guard let context = CGContext(data: nil, width: 40, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw VoiceFailure(message: "Could not allocate generated pixels") }
        var shade: CGFloat = 0.1
        return CaptureSession(target: .display(1, region: bounds), frame: bounds) { [unowned self] expected in
            let captured = clock
            if holdingShots { await withCheckedContinuation { shotWaiters.append($0) } }
            shade += 0.3
            context.setFillColor(CGColor(gray: shade, alpha: 1))
            context.fill(CGRect(origin: .zero, size: bounds.size))
            guard let image = context.makeImage() else { throw CaptureIssue.noImage }
            return CapturedFrame(image: image, frame: expected, captured: captured)
        }
    }
}

@MainActor
enum VoiceCheck {
    static let textType = NSPasteboard.PasteboardType("public.utf8-plain-text")

    static func notes(_ lines: String) -> String {
        let tagged = lines.replacing(/\[(\d+)\] ([^\n]*)/) { "<screenshot index=\"\($0.1)\">\($0.2)</screenshot>" }
        return "<spoken_notes>\n\(tagged)\n</spoken_notes>"
    }

    static func expect(_ condition: Bool, _ message: String) throws {
        guard condition else { throw VoiceFailure(message: message) }
    }

    static func waitUntil(_ what: String, seconds: Double = 10, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(seconds))
        while !condition() {
            guard ContinuousClock.now < deadline else { throw VoiceFailure(message: "Timed out waiting until \(what)") }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    static func quiet() async throws {
        try await Task.sleep(for: .milliseconds(250))
    }

    static func mark(_ session: CaptureSession) async throws {
        session.select(.pen, at: session.frame)
        session.newScreenshot()
        session.begin(at: CGPoint(x: 10, y: 10))
        session.end(at: CGPoint(x: 15, y: 15))
        await session.pendingMark?.value
    }

    static func subviews(of view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap { subviews(of: $0) }
    }

    static func shows(_ text: String, in view: NSView?) -> Bool {
        subviews(of: view ?? NSView()).compactMap { $0 as? NSTextField }.contains { $0.stringValue == text && !$0.isHidden }
    }

    static func button(_ identity: String, in view: NSView) throws -> DockButton {
        guard let button = subviews(of: view).compactMap({ $0 as? DockButton })
            .first(where: { $0.identifier?.rawValue == identity }) else {
            throw VoiceFailure(message: "Missing AppKit action: \(identity)")
        }
        return button
    }

    static func key(_ code: UInt16, _ characters: String) throws -> NSEvent {
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                           windowNumber: 0, context: nil, characters: characters,
                                           charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code) else {
            throw VoiceFailure(message: "Could not make a local key event")
        }
        return event
    }

    static func enter() throws -> NSEvent { try key(36, "\r") }
    static func escape() throws -> NSEvent { try key(53, "\u{1b}") }

    static func copiedText(_ rig: VoiceRig) -> String? {
        rig.pasteboard.pasteboardItems?.first?.string(forType: textType)
    }
}

extension AnnotateApp {
    func openReview() async {
        showReview()
        await openingCaptures?.value
    }

    func openPreview() async {
        handle(.viewer)
        await openingCaptures?.value
    }

    func attachVoiceFixture(_ session: CaptureSession) -> RecordingDock {
        anchor = DisplayArea(id: 1, frame: session.frame)
        self.session = session
        let recording = makeRecordingDock()
        self.recording = recording
        place(recording.view)
        session.changed = { [weak self] in self?.updateSession() }
        session.transformed = { [weak self] notes in self?.transformedNotes(notes) }
        startVoice()
        updateSession()
        return recording
    }
}

@MainActor
final class RecordedArchive: SessionArchive {
    var saved: [FinishedSession] = []
    var refusal: String?
    var inspect: ((FinishedSession) throws -> Void)?
    var holding = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func release() {
        holding = false
        let waiting = waiters
        waiters = []
        for waiter in waiting { waiter.resume() }
    }

    func save(_ session: FinishedSession) async throws {
        if holding { await withCheckedContinuation { waiters.append($0) } }
        if let refusal { throw VoiceFailure(message: refusal) }
        try inspect?(session)
        saved.append(session)
    }
}

final class RefusingPasteboard: NSPasteboard {
    override func writeObjects(_ objects: [any NSPasteboardWriting]) -> Bool { false }
}
