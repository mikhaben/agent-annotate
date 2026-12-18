import Foundation

struct Transformation: Codable, Equatable {
    var instruction: String
    var providerID: String
    var model: String

    enum CodingKeys: String, CodingKey {
        case instruction, model
        case providerID = "provider"
    }

    init(instruction: String, provider: Provider, model: String) {
        self.instruction = instruction
        providerID = provider.rawValue
        self.model = model
    }

    var provider: Provider? {
        get { Provider(rawValue: providerID) }
        set { if let newValue { providerID = newValue.rawValue } }
    }

    var providerName: String { provider?.name ?? providerID }

    var modelName: String? { provider?.textModels.first { $0.id == model }?.name }
}

typealias TextTransport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

struct TextFailure: LocalizedError, Equatable {
    let message: String
    var errorDescription: String? { message }
}

enum TextClient {
    static let minimumOutputTokens = 4_096
    static let maximumOutputTokens = 32_768
    static let reasoningOutputTokens = 2_048
    static let groqQwenOutputTokens = 16_384
    static let minimumSeconds = 30
    static let maximumSeconds = 600
    static let charactersPerSecond = 75

    static func systemPrompt(_ instruction: String) -> String {
        """
        INSTRUCTION
        \(instruction.trimmingCharacters(in: .whitespacesAndNewlines))

        OUTPUT RULES
        The user message is a note someone spoke while marking up their screen. Apply the instruction above to it.
        Reply with the resulting text and nothing else: no preface, explanation, quotes or markdown fence.
        Never answer the note, ask a question about it or say that no text was given.
        If the note is short, unclear or already fine, reply with it unchanged.
        """
    }

    static func budget(_ step: Transformation, characters: Int) -> Int {
        let budget = min(maximumOutputTokens, max(minimumOutputTokens, characters + reasoningOutputTokens))
        guard step.provider == .groq, bare(step.model) == "qwen3.8-27b" else { return budget }
        return min(budget, groqQwenOutputTokens)
    }

    static func timeout(characters: Int) -> TimeInterval {
        TimeInterval(min(maximumSeconds, minimumSeconds + characters / charactersPerSecond))
    }

    static func request(_ step: Transformation, key: String, text: String) throws -> URLRequest {
        guard let provider = step.provider, let base = provider.endpoint, provider.writesText else {
            throw TextFailure(message: "\(step.providerName) does not run transformations.")
        }
        struct Message: Encodable {
            let role: String
            let content: String
        }
        struct Body: Encodable {
            let model: String
            let messages: [Message]
            let temperature: Double?
            let reasoningEffort: String?
            let maxCompletionTokens: Int?
            let maxTokens: Int?

            enum CodingKeys: String, CodingKey {
                case model, messages, temperature
                case reasoningEffort = "reasoning_effort"
                case maxCompletionTokens = "max_completion_tokens"
                case maxTokens = "max_tokens"
            }
        }
        let budget = budget(step, characters: text.count)
        let completionField = step.provider == .openai || step.provider == .groq
        let body = Body(model: step.model,
                        messages: [Message(role: "system", content: systemPrompt(step.instruction)),
                                   Message(role: "user", content: text)],
                        temperature: rejectsTemperature(step.model) ? nil : 0.3,
                        reasoningEffort: reasoningEffort(provider, step.model),
                        maxCompletionTokens: completionField ? budget : nil,
                        maxTokens: completionField ? nil : budget)
        var request = URLRequest(url: base.appending(path: "chat/completions"))
        request.httpMethod = "POST"
        request.timeoutInterval = timeout(characters: text.count)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONEncoder().encode(body)
        return request
    }

    static func run(_ step: Transformation, key: String, text: String, send: TextTransport) async throws -> String {
        let request = try request(step, key: key, text: text)
        let name = step.providerName
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await send(request)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as URLError where error.code == .timedOut {
            throw TextFailure(message: "\(name) did not answer within \(Int(request.timeoutInterval)) seconds.")
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw TextFailure(message: "\(name) is unreachable: \(error.localizedDescription)")
        }
        try Task.checkCancellation()
        do {
            return try reply(data, response: response, step: step, budget: budget(step, characters: text.count))
        } catch let failure as TextFailure {
            throw TextFailure(message: failure.message.replacingOccurrences(of: key, with: "[key]"))
        }
    }

    static func reply(_ data: Data, response: URLResponse, step: Transformation, budget: Int) throws -> String {
        let name = step.providerName
        guard let http = response as? HTTPURLResponse else {
            throw TextFailure(message: "\(name) sent no HTTP response.")
        }
        guard (200..<300).contains(http.statusCode) else {
            let reason = providerMessage(data) ?? snippet(data)
            throw TextFailure(message: "\(name) returned HTTP \(http.statusCode)" + (reason.map { ": \($0)" } ?? "."))
        }
        struct Chunk: Decodable {
            let type: String
            let text: String?
        }
        struct Message: Decodable {
            let content: String?
            let refused: Bool

            enum CodingKeys: String, CodingKey { case content, refusal }

            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                let refusal = try container.decodeIfPresent(String.self, forKey: .refusal) ?? ""
                let chunks = try? container.decode([Chunk].self, forKey: .content)
                refused = !refusal.isEmpty || chunks?.contains { $0.type == "refusal" } == true
                if let chunks {
                    content = chunks.filter { $0.type == "text" }.compactMap(\.text).joined()
                } else {
                    content = try container.decodeIfPresent(String.self, forKey: .content)
                }
            }
        }
        struct Choice: Decodable {
            let message: Message
            let finishReason: String?

            enum CodingKeys: String, CodingKey {
                case message
                case finishReason = "finish_reason"
            }
        }
        struct Body: Decodable { let choices: [Choice] }
        guard let choice = (try? JSONDecoder().decode(Body.self, from: data))?.choices.first else {
            throw TextFailure(message: "\(name) sent a reply this app cannot read.")
        }
        switch choice.finishReason {
        case nil, "stop": break
        case "length", "model_length":
            throw TextFailure(message: "\(name) stopped at the \(budget)-token output limit before the text was done.")
        case let reason?:
            throw TextFailure(message: "\(name) ended the reply early: \(reason).")
        }
        guard !choice.message.refused else { throw TextFailure(message: "\(name) refused the request.") }
        guard let content = choice.message.content else {
            throw TextFailure(message: "\(name) sent a reply without text.")
        }
        return content
    }

    static func providerMessage(_ data: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let error = root["error"] as? [String: Any], let message = error["message"] as? String { return message }
        if let message = root["message"] as? String { return message }
        if let detail = root["detail"] as? [[String: Any]] {
            let parts = detail.compactMap { $0["msg"] as? String }
            if !parts.isEmpty { return parts.joined(separator: "; ") }
        }
        return root["error"] as? String
    }

    private static func snippet(_ data: Data) -> String? {
        let text = String(decoding: data.prefix(1_200), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : String(text.prefix(300))
    }

    private static func bare(_ model: String) -> String {
        let lowered = model.lowercased()
        return lowered.split(separator: "/").last.map(String.init) ?? lowered
    }

    private static func claude(_ model: String, _ families: [String]) -> Bool {
        let name = bare(model).replacingOccurrences(of: ".", with: "-")
        return name.hasPrefix("claude") && families.contains { name.contains($0) }
    }

    static func rejectsTemperature(_ model: String) -> Bool {
        let name = bare(model)
        return name.hasPrefix("gpt-5") || name.hasPrefix("gpt-6")
            || claude(model, ["fable", "mythos", "opus-4-7", "opus-4-8", "opus-5", "sonnet-5", "haiku-5"])
    }

    static func reasoningEffort(_ provider: Provider, _ model: String) -> String? {
        let name = bare(model)
        if name.hasPrefix("gpt-oss") { return "low" }
        if ["gpt-5.4", "gpt-5.5", "gpt-5.6"].contains(where: name.hasPrefix) { return "none" }
        if name.hasPrefix("gpt-6") {
            let acceptsNone = ["gpt-6-sol", "gpt-6-luna", "gpt-6.1-terra"].contains(where: name.hasPrefix)
            return acceptsNone && !name.hasSuffix("-pro") ? "none" : "low"
        }
        switch provider {
        case .groq: return name.hasPrefix("qwen3") ? "none" : nil
        case .mistral: return name == "mistral-large-latest" || name.hasPrefix("mistral-large-4") ? "low" : nil
        case .openrouter:
            if claude(model, ["sonnet-5-5", "fable", "mythos", "opus-5-5"]) { return "low" }
            if claude(model, ["opus-5", "sonnet-5", "haiku-5-5"]) { return "none" }
            let gemini = (name.hasPrefix("gemini-3") || name.hasPrefix("gemini-4")) && !name.contains("flash-lite")
            return gemini ? "low" : nil
        default: return nil
        }
    }
}

@MainActor
final class NoteTransformer {
    enum Outcome: Equatable {
        case untouched, needed, running
        case done(String)
        case failed(String)
    }

    private struct Run {
        let notes: String
        let steps: [Transformation]
        var outcome: Outcome
    }

    var changed: (() -> Void)?
    var blocked: () -> String? = { nil }
    private(set) var requests = 0
    private let steps: () -> [Transformation]
    private let key: (Provider) throws -> String?
    private let send: TextTransport
    private var cache: [String: String] = [:]
    private var run: Run?
    private var job: Task<Void, Never>?
    private var generation = 0

    init(steps: @escaping () -> [Transformation], key: @escaping (Provider) throws -> String?,
         send: @escaping TextTransport) {
        self.steps = steps
        self.key = key
        self.send = send
    }

    func outcome(for notes: String?) -> Outcome {
        if notes != nil, let reason = blocked() { return .failed(reason) }
        let steps = steps()
        guard let notes, !steps.isEmpty else { return .untouched }
        guard let run, run.notes == notes, run.steps == steps else { return .needed }
        return run.outcome
    }

    func start(_ notes: String) {
        guard outcome(for: notes) == .needed else { return }
        launch(notes)
    }

    func retry() {
        guard let run, case .failed = run.outcome else { return }
        launch(run.notes)
    }

    func keyChanged() {
        guard let run, run.outcome == .running else { return }
        launch(run.notes)
    }

    func settled() async {
        while let job {
            await job.value
            if self.job == job { return }
        }
    }

    func cancel() {
        generation += 1
        job?.cancel()
        job = nil
        run = nil
        cache.removeAll()
    }

    private func launch(_ notes: String) {
        generation += 1
        let current = generation
        let steps = steps()
        job?.cancel()
        run = Run(notes: notes, steps: steps, outcome: .running)
        job = Task { [weak self] in
            guard let self else { return }
            let outcome: Outcome
            do {
                outcome = .done(try await transform(notes, steps: steps))
            } catch is CancellationError {
                return
            } catch {
                outcome = .failed(error.localizedDescription)
            }
            guard current == generation else { return }
            run?.outcome = outcome
            job = nil
            changed?()
        }
        changed?()
    }

    private func transform(_ notes: String, steps: [Transformation]) async throws -> String {
        var lines = notes.components(separatedBy: "\n")
        for index in lines.indices where index > 0 || lines[index] != SpokenNotes.heading {
            let (label, body) = Self.split(lines[index])
            guard !body.isEmpty else { continue }
            lines[index] = label + (try await transform(line: body, steps: steps))
        }
        return lines.joined(separator: "\n")
    }

    private func transform(line: String, steps: [Transformation]) async throws -> String {
        let cacheKey = steps.map { "\($0.providerID)\u{1}\($0.model)\u{1}\($0.instruction)" }
            .joined(separator: "\u{2}") + "\u{3}" + line
        if let cached = cache[cacheKey] { return cached }
        var text = line
        for (index, step) in steps.enumerated() {
            let prefix = "Transformation \(index + 1) failed: "
            let stepKey: String
            do {
                guard let provider = step.provider else {
                    throw TextFailure(message: "“\(step.providerID)” is not a provider this version knows.")
                }
                guard step.modelName != nil else {
                    throw TextFailure(message: "“\(step.model)” is not a \(provider.name) model this version knows.")
                }
                guard let saved = try key(provider) else {
                    throw TextFailure(message: "no \(provider.name) key is saved.")
                }
                stepKey = saved
            } catch {
                throw TextFailure(message: prefix + error.localizedDescription)
            }
            requests += 1
            let reply: String
            do {
                reply = try await TextClient.run(step, key: stepKey, text: text, send: send)
            } catch let failure as TextFailure {
                throw TextFailure(message: prefix + failure.message)
            }
            let output = Self.oneLine(reply)
            if !output.isEmpty { text = output }
        }
        cache[cacheKey] = text
        return text
    }

    static func split(_ line: String) -> (label: String, body: String) {
        guard line.hasPrefix("["), let close = line.firstIndex(of: "]"),
              Int(line[line.index(after: line.startIndex)..<close]) != nil,
              line[line.index(after: close)...].hasPrefix(" ") else { return ("", line) }
        let start = line.index(close, offsetBy: 2)
        return (String(line[..<start]), String(line[start...]))
    }

    static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}
