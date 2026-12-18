import AVFoundation

struct SessionAudioIssue: LocalizedError {
    let reason: String
    var errorDescription: String? { reason }
}

enum SessionAudio {
    static let chunkFrames: AVAudioFrameCount = 16_000 * 30

    static func write(_ samples: [Float], sampleRate: Double, to url: URL) throws {
        guard sampleRate > 0, let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1,
                                                         interleaved: false) else {
            throw SessionAudioIssue(reason: "Voice audio at \(Int(sampleRate)) Hz cannot be encoded.")
        }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
        ]
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32,
                                   interleaved: false)
        defer { file.close() }
        var start = 0
        while start < samples.count {
            let count = min(Int(chunkFrames), samples.count - start)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)),
                  let channel = buffer.floatChannelData?[0] else {
                throw SessionAudioIssue(reason: "Voice audio could not be buffered for encoding.")
            }
            samples.withUnsafeBufferPointer { source in
                guard let base = source.baseAddress else { return }
                channel.update(from: base + start, count: count)
            }
            buffer.frameLength = AVAudioFrameCount(count)
            try file.write(from: buffer)
            start += count
        }
    }

    static func read(_ url: URL, sampleRate: Double) throws -> [Float] {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let format = file.processingFormat
        guard format.sampleRate == sampleRate, format.channelCount == 1 else {
            throw SessionAudioIssue(reason: "\(url.lastPathComponent) is \(Int(format.sampleRate)) Hz with "
                + "\(format.channelCount) channels; Transcribe again needs \(Int(sampleRate)) Hz mono.")
        }
        var samples: [Float] = []
        samples.reserveCapacity(Int(file.length))
        while file.framePosition < file.length {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunkFrames) else {
                throw SessionAudioIssue(reason: "Voice audio could not be buffered for decoding.")
            }
            try file.read(into: buffer)
            guard buffer.frameLength > 0, let channel = buffer.floatChannelData?[0] else { break }
            samples.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
        }
        return samples
    }
}
