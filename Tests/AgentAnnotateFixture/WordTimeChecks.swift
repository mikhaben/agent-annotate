@testable import AgentAnnotateKit
import Foundation
import Synchronization
import VikyEngineCore

@MainActor
enum WordTimeCheck {
    static func run() async throws {
        let text = "Move this header. So, another screen: it's 3.5 times too big!"
        let groq = try await notes(.groq, text, """
        {"text":"\(text)","words":[{"word":"Move","start":0.2,"end":0.4},{"word":"this","start":0.5,"end":0.7},
        {"word":"header","start":0.8,"end":1.1},{"word":"So","start":1.6,"end":1.8},{"word":"another","start":2.1,"end":2.4},
        {"word":"screen","start":2.5,"end":2.8},{"word":"its","start":3.0,"end":3.1},{"word":"3.5","start":3.2,"end":3.5},
        {"word":"times","start":3.6,"end":3.8},{"word":"too","start":3.9,"end":4.0},{"word":"big","start":4.1,"end":4.3}]}
        """)
        let placed = """
        <spoken_notes>
        <screenshot index="1">Move this header.</screenshot>
        <screenshot index="2">So, another screen: it's 3.5 times too big!</screenshot>
        </spoken_notes>
        """
        try VoiceCheck.expect(groq.notes == placed, "Groq words must sit under the screenshot they were said over, got \(groq.notes ?? "nil")")
        for field in ["name=\"response_format\"\r\n\r\nverbose_json\r\n", "name=\"timestamp_granularities[]\"\r\n\r\nword\r\n",
                      "name=\"model\"", "name=\"file\"", "RIFF"] {
            try VoiceCheck.expect(groq.body.range(of: Data(field.utf8)) != nil, "The Groq upload must carry \(field)")
        }
        let eleven = try await notes(.elevenlabs, text, """
        {"text":"\(text)","words":[{"text":"Move","type":"word","start":0.2,"end":0.4},{"text":" ","type":"spacing","start":0.4,"end":0.5},
        {"text":"header.","type":"word","start":0.8,"end":1.1},{"text":"So,","type":"word","start":1.6,"end":1.8},
        {"text":"big!","type":"word","start":4.1,"end":4.3}]}
        """)
        try VoiceCheck.expect(eleven.notes == placed, "Words the provider left without a time must stay beside their neighbours, got \(eleven.notes ?? "nil")")
        for provider in [Provider.openai, .elevenlabs, .xai] {
            let plain = try await notes(provider, text, "{\"text\":\"\(text)\"}")
            try VoiceCheck.expect(plain.notes == "<spoken_notes>\n\(text)\n</spoken_notes>" && plain.body.range(of: Data("verbose_json".utf8)) == nil,
                                  "\(provider.name) without word times must keep every word unplaced and an unchanged request")
        }
    }

    private static func notes(_ provider: Provider, _ text: String, _ answer: String) async throws -> (notes: String?, body: Data) {
        let sent = Mutex(Data())
        let engine = provider.transcriber(model: provider.voiceModels[0].id, apiKey: "synthetic-key") { request, _ in
            sent.withLock { $0 = request.httpBody ?? Data() }
            return Data(answer.utf8)
        }
        var take: SpokenTake?
        for try await result in engine.transcribe(.samples([Float](repeating: 0.1, count: 80_000), sampleRate: 16_000)) where result.state == .final {
            take = SpokenTake(text: result.text, words: result.words, timing: TakeTiming(firstSample: 1_000_000_000, observedOffset: 0))
        }
        let shots = [NotesShot(captured: 1_600_000_000, kept: true), NotesShot(captured: 3_300_000_000, kept: true)]
        return (SpokenNotes.block(takes: take.map { [$0] } ?? [], shots: shots), sent.withLock { $0 })
    }
}
