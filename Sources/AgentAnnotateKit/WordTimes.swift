import Foundation
import Synchronization
import VikyEngineAppleSupport
import VikyEngineCore
import VikyRustRecognition

enum WordTimes {
    private struct Answer: Decodable {
        let words: [Word]?
    }

    private struct Word: Decodable {
        let word: String?
        let text: String?
        let start: Double?
        let end: Double?
    }

    static func asking(_ request: URLRequest) -> URLRequest {
        let marker = "boundary="
        guard let body = request.httpBody, let type = request.value(forHTTPHeaderField: "Content-Type"),
              let boundary = type.range(of: marker).map({ type[$0.upperBound...] }) else { return request }
        let fields = [("response_format", "verbose_json"), ("timestamp_granularities[]", "word")]
        let parts = fields.map { "--\(boundary)\r\nContent-Disposition: form-data; name=\"\($0.0)\"\r\n\r\n\($0.1)\r\n" }
        var asking = request
        asking.httpBody = Data(parts.joined().utf8) + body
        return asking
    }

    static func heard(in answer: Data) -> [WordTiming] {
        let words = (try? JSONDecoder().decode(Answer.self, from: answer))?.words ?? []
        return words.compactMap { word in
            guard let text = word.word ?? word.text, let start = word.start, start.isFinite, start >= 0 else { return nil }
            return WordTiming(word: text, start: start, end: max(start, word.end ?? start))
        }
    }

    static func place(_ text: String, by heard: [WordTiming]) -> [WordTiming]? {
        let written = text.split(whereSeparator: \.isWhitespace).map(String.init)
        let spoken = heard.map { (bare: bare($0.word), time: $0) }.filter { !$0.bare.isEmpty }
        let changes = written.map(bare).difference(from: spoken.map(\.bare))
        let dropped = Set(changes.removals.map(offset))
        let added = Set(changes.insertions.map(offset))
        let matches = zip(written.indices.filter { !added.contains($0) }, spoken.indices.filter { !dropped.contains($0) })
        var known: [(index: Int, time: WordTiming)] = []
        for (index, match) in matches where spoken[match].time.start >= known.last?.time.start ?? 0 {
            known.append((index, spoken[match].time))
        }
        guard let first = known.first else { return nil }
        var placed = written[..<first.index].map { WordTiming(word: $0, start: first.time.start, end: first.time.start) }
        for (position, (index, time)) in known.enumerated() {
            placed.append(WordTiming(word: written[index], start: time.start, end: time.end))
            let next = position + 1 < known.count ? known[position + 1] : (index: written.count, time: time)
            let untimed = written[(index + 1)..<next.index]
            let share = max(0, next.time.start - time.end) / Double(max(1, untimed.count))
            for (step, word) in untimed.enumerated() {
                placed.append(WordTiming(word: word, start: time.end + share * Double(step), end: time.end + share * Double(step + 1)))
            }
        }
        return placed
    }

    private static func offset(_ change: CollectionDifference<String>.Change) -> Int {
        switch change {
        case let .insert(offset, _, _), let .remove(offset, _, _): offset
        }
    }

    private static func bare(_ word: String) -> String {
        String(word.lowercased().filter { $0.isLetter || $0.isNumber })
    }
}

struct TimedTranscriber: STTEngine {
    private final class Heard: Sendable {
        let words = Mutex<[WordTiming]>([])
    }

    let engine: RustCloudSTTEngine
    private let heard: Heard

    var id: ModuleID { engine.id }
    var capabilities: STTCapabilities { engine.capabilities }

    init(route: RustCloudSTTEngine.Route, apiKey: String, asksForWords: Bool, send: RustCloudSTTEngine.Send?) {
        let heard = Heard()
        let send = send ?? { try await STTHTTP.sendOnce($0, timeout: $1, module: .stt) }
        self.heard = heard
        engine = RustCloudSTTEngine(route: route, apiKey: apiKey, compress: false, send: { request, timeout in
            let answer = try await send(asksForWords ? WordTimes.asking(request) : request, timeout)
            heard.words.withLock { $0 = WordTimes.heard(in: answer) }
            return answer
        })
    }

    func isAvailable() async -> Bool { await engine.isAvailable() }
    func prepare() async throws(EngineFailure) { try await engine.prepare() }

    func transcribe(_ audio: STTAudioSource) -> AsyncThrowingStream<STTResult, Error> {
        let results = engine.transcribe(audio)
        return AsyncThrowingStream { continuation in
            let job = Task {
                do {
                    for try await result in results { continuation.yield(timed(result)) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in job.cancel() }
        }
    }

    private func timed(_ result: STTResult) -> STTResult {
        guard result.state == .final, result.words == nil, result.segments == nil else { return result }
        var result = result
        result.words = WordTimes.place(result.text, by: heard.words.withLock { $0 })
        return result
    }
}
