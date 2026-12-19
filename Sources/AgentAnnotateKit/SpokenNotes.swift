import AnnotateCore
import Foundation
import VikyEngineCore

struct TakeTiming: Equatable {
    var firstSample: UInt64?
    var observedOffset: UInt64?
}

enum SpokenTake: Equatable {
    case timed([TimedWord])
    case untimed(String)

    struct TimedWord: Equatable {
        let text: String
        let start: UInt64
        let opens: Bool
    }

    static let sentencePause = 1.5

    init?(text: String, words: [WordTiming]?, timing: TakeTiming) {
        let trimmed = Self.oneLine(text)
        if let words, let first = timing.firstSample,
           annotate_take_is_timed(!words.isEmpty, timing.observedOffset != nil, timing.observedOffset ?? 0) {
            let timed = words.indices.compactMap { index -> TimedWord? in
                let word = words[index]
                let text = Self.oneLine(word.word)
                guard !text.isEmpty, word.start.isFinite else { return nil }
                let offset = UInt64((max(0, word.start) * 1_000_000_000).rounded())
                let (start, overflow) = first.addingReportingOverflow(offset)
                return overflow ? nil : TimedWord(text: text, start: start, opens: index == 0 || Self.ends(words[index - 1], before: word))
            }
            if timed.count == words.count {
                self = .timed(timed)
                return
            }
        }
        guard !trimmed.isEmpty else { return nil }
        self = .untimed(trimmed)
    }

    private static func ends(_ word: WordTiming, before next: WordTiming) -> Bool {
        if next.start - word.end >= sentencePause { return true }
        let last = word.word.trimmingCharacters(in: .whitespaces).last { !$0.isPunctuation || ".!?…。！？".contains($0) }
        return last.map { ".!?…。！？".contains($0) } ?? false
    }

    private static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}

struct NotesShot: Equatable {
    let captured: UInt64
    let kept: Bool
}

enum SpokenNotes {
    static let opening = "<spoken_notes>"
    static let closing = "</spoken_notes>"

    static func wrap(_ lines: [String]) -> String { ([opening] + lines + [closing]).joined(separator: "\n") }

    static func compose(instructions: String, takes: [SpokenTake], shots: [NotesShot]) -> String {
        join(instructions: instructions, notes: block(takes: takes, shots: shots))
    }

    static func join(instructions: String, notes: String?) -> String {
        guard let notes else { return instructions }
        return instructions.isEmpty ? notes : instructions + "\n\n" + notes
    }

    static func block(takes: [SpokenTake], shots: [NotesShot]) -> String? {
        var units: [(text: String, spoken: AnnotateSpoken)] = []
        for take in takes {
            switch take {
            case let .timed(words):
                units += words.map { ($0.text, AnnotateSpoken(start: $0.start, timed: true, opens: $0.opens)) }
            case let .untimed(text):
                units.append((text, AnnotateSpoken(start: 0, timed: false, opens: true)))
            }
        }
        guard !units.isEmpty else { return nil }
        let shotData = shots.map { AnnotateShot(captured: $0.captured, kept: $0.kept) }
        let spoken = units.map(\.spoken)
        var unitLines = [Int](repeating: 0, count: units.count)
        var labels = [Int](repeating: 0, count: units.count)
        let count = shotData.withUnsafeBufferPointer { shots in
            spoken.withUnsafeBufferPointer { spoken in
                unitLines.withUnsafeMutableBufferPointer { lines in
                    labels.withUnsafeMutableBufferPointer { labels in
                        annotate_plan_notes(shots.baseAddress, shots.count, spoken.baseAddress, spoken.count,
                                            lines.baseAddress, labels.baseAddress)
                    }
                }
            }
        }
        guard count > 0 else { preconditionFailure("A non-empty spoken note must plan at least one line") }
        let lines = (0..<count).map { line in
            let words = zip(units, unitLines).filter { $0.1 == line }.map(\.0.text).joined(separator: " ")
            return SpokenLine(shot: labels[line] == 0 ? nil : labels[line] - 1, text: words).written
        }
        return wrap(lines)
    }
}
