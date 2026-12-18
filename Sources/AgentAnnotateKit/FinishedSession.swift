import Foundation

struct FinishedSession {
    struct VoiceTake {
        let samples: [Float]
        let sampleRate: Double
        let transcript: String?
        let screenshot: Int?
        var timing: TakeTiming = TakeTiming()
    }

    let startedAt: Date
    let finishedAt: Date
    let target: String
    let copiedText: String
    let instructions: String
    let spokenNotes: String
    let screenshots: [Data]
    let video: URL?
    let voice: [VoiceTake]
    let voiceProvider: String?
    let voiceModel: String?
    var notesShots: [NotesShot] = []
}

@MainActor
protocol SessionArchive: AnyObject {
    func save(_ session: FinishedSession) async throws
}

struct SessionArchiveUnavailable: LocalizedError {
    var errorDescription: String? { "History is not available in this build." }
}

@MainActor
final class UnavailableSessionArchive: SessionArchive {
    func save(_ session: FinishedSession) async throws {
        throw SessionArchiveUnavailable()
    }
}
