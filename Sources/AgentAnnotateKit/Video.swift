import AVFoundation
import CoreMedia
import ScreenCaptureKit

struct VideoClip {
    let url: URL
    let start: UInt64
}

struct VoiceStretch: Equatable {
    let start: UInt64
    let samples: ArraySlice<Float>
}

@MainActor
final class SilentVideo {
    let directory: URL
    private var current: VideoSegment?
    private var stopping: (job: Task<Void, Never>, hasFrame: Bool)?
    var completed: [VideoClip] = []
    private var savedClipCount = 0
    private var sequence = 0
    private var discarded = false
    private var failure: (any Error)?

    init(temporaryRoot: URL = FileManager.default.temporaryDirectory) throws {
        let template = temporaryRoot.appending(path: "annotate-XXXXXX").path
        var buffer = Array(template.utf8CString)
        let created = buffer.withUnsafeMutableBufferPointer { storage -> String? in
            guard let base = storage.baseAddress, let path = mkdtemp(base) else { return nil }
            return String(cString: path)
        }
        guard let created else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        directory = URL(fileURLWithPath: created, isDirectory: true)
    }

    var clipsAvailable: Bool { current != nil || stopping != nil || !completed.isEmpty || failure != nil }

    var hasUnsavedRecording: Bool {
        current?.hasFrame == true || stopping?.hasFrame == true || completed.count > savedClipCount
    }

    func start(_ request: CaptureRequest, at clock: UInt64) async throws {
        await stopping?.job.value
        try Task.checkCancellation()
        guard !discarded, current == nil else { return }
        if let failure { throw failure }
        sequence += 1
        let file = directory.appending(path: "\(sequence).mov")
        let segment = try VideoSegment(request, url: file, opened: clock)
        current = segment
        do {
            try await segment.start()
        } catch {
            if current === segment { current = nil }
            throw error
        }
    }

    func follow(_ request: CaptureRequest) async throws {
        try await current?.follow(request)
    }

    func pause(at clock: UInt64) {
        guard let segment = current else { return }
        current = nil
        segment.accepting = false
        let job = Task {
            do {
                if let clip = try await segment.finish(at: clock), !discarded {
                    completed.append(clip)
                }
            } catch {
                if !discarded { failure = error }
            }
            stopping = nil
            if discarded { removeTemporaryFiles() }
        }
        stopping = (job, segment.hasFrame)
    }

    func save(to destination: URL, voice: [VoiceStretch] = [], sampleRate: Double = VoiceAudio.sampleRate) async throws {
        await stopping?.job.value
        try Task.checkCancellation()
        guard !discarded else { throw CancellationError() }
        if let failure {
            if !completed.isEmpty { self.failure = nil }
            throw failure
        }
        let clips = completed
        guard !clips.isEmpty else { throw CaptureIssue.noVideo }
        let movie = AVMutableComposition()
        guard let track = movie.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw CaptureIssue.noVideo }
        var end = CMTime.zero
        var spans: [(start: UInt64, seconds: Double)] = []
        for clip in clips {
            let video = AVURLAsset(url: clip.url)
            guard let source = try await video.loadTracks(withMediaType: .video).first else {
                throw CaptureIssue.noVideo
            }
            let range = try await source.load(.timeRange)
            try track.insertTimeRange(range, of: source, at: end)
            end = CMTimeAdd(end, range.duration)
            spans.append((clip.start, range.duration.seconds))
        }
        let soundtrack = voice.isEmpty ? [] : Self.soundtrack(voice, over: spans, sampleRate: sampleRate)
        if !soundtrack.isEmpty {
            let audio = AVURLAsset(url: try writeSoundtrack(soundtrack, sampleRate: sampleRate))
            guard let source = try await audio.loadTracks(withMediaType: .audio).first,
                  let sound = movie.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
            else { throw CaptureIssue.noVideo }
            let range = try await source.load(.timeRange)
            try sound.insertTimeRange(CMTimeRange(start: .zero, duration: CMTimeMinimum(range.duration, end)), of: source, at: .zero)
        }
        try Task.checkCancellation()
        guard !discarded, let exporter = AVAssetExportSession(asset: movie, presetName: AVAssetExportPresetPassthrough)
        else { throw CaptureIssue.noVideo }
        try await exporter.export(to: destination, as: .mov)
        savedClipCount = max(savedClipCount, clips.count)
    }

    static func soundtrack(_ voice: [VoiceStretch], over clips: [(start: UInt64, seconds: Double)],
                           sampleRate: Double) -> [Float] {
        let seconds = clips.reduce(0) { $0 + $1.seconds }
        var track = [Float](repeating: 0, count: Int((seconds * sampleRate).rounded()))
        var offset = 0.0
        for clip in clips {
            let opening = Int((offset * sampleRate).rounded())
            offset += clip.seconds
            let closing = min(track.count, Int((offset * sampleRate).rounded()))
            for stretch in voice {
                let shift = (Double(stretch.start) - Double(clip.start)) / 1_000_000_000 * sampleRate
                let start = opening + Int(shift.rounded())
                let from = max(opening, start)
                let to = min(closing, start + stretch.samples.count)
                guard from < to else { continue }
                let first = stretch.samples.startIndex + from - start
                track.replaceSubrange(from..<to, with: stretch.samples[first..<(first + to - from)])
            }
        }
        return track
    }

    private func writeSoundtrack(_ samples: [Float], sampleRate: Double) throws -> URL {
        let url = directory.appending(path: "Soundtrack.caf")
        try? FileManager.default.removeItem(at: url)
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData?[0]
        else { throw CaptureIssue.noVideo }
        samples.withUnsafeBufferPointer { source in
            guard let base = source.baseAddress else { return }
            channel.update(from: base, count: samples.count)
        }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
        ])
        try file.write(from: buffer)
        file.close()
        return url
    }

    func discard() {
        discarded = true
        pause(at: 0)
        if stopping == nil { removeTemporaryFiles() }
    }

    func removeTemporaryFiles() {
        try? FileManager.default.removeItem(at: directory)
    }
}

@MainActor
final class ClipWriter {
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let url: URL
    private let opened: UInt64
    private var started = false
    private var last: CMSampleBuffer?
    private var failure: (any Error)?
    private static let frame = CMTime(value: 1, timescale: 30)

    init(url: URL, width: Int, height: Int, opened: UInt64) throws {
        self.url = url
        self.opened = opened
        writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
        ])
        input.expectsMediaDataInRealTime = true
        guard writer.canAdd(input) else { throw CaptureIssue.noVideo }
        writer.add(input)
    }

    var hasFrame: Bool { last != nil }

    func append(_ sample: CMSampleBuffer) {
        guard failure == nil else { return }
        do {
            if !started {
                guard writer.startWriting() else { throw writer.error ?? CaptureIssue.noVideo }
                writer.startSession(atSourceTime: Self.time(opened))
                started = true
            }
            guard input.isReadyForMoreMediaData else { return }
            let frame = last != nil ? sample
                : try Self.copy(sample, at: CMTimeMinimum(Self.time(opened), sample.presentationTimeStamp))
            guard input.append(frame) else { throw writer.error ?? CaptureIssue.noVideo }
            last = frame
        } catch {
            failure = error
        }
    }

    func finish(at closed: UInt64) async throws -> VideoClip? {
        if let failure {
            cancel()
            throw failure
        }
        guard let last, closed > opened else {
            cancel()
            return nil
        }
        let end = Self.time(closed)
        let tail = CMTimeSubtract(end, Self.frame)
        if last.presentationTimeStamp < tail, input.isReadyForMoreMediaData {
            guard input.append(try Self.copy(last, at: tail)) else { throw writer.error ?? CaptureIssue.noVideo }
        }
        writer.endSession(atSourceTime: end)
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? CaptureIssue.noVideo }
        return VideoClip(url: url, start: opened)
    }

    func cancel() { writer.cancelWriting() }

    private static func time(_ clock: UInt64) -> CMTime {
        CMTime(value: CMTimeValue(clock), timescale: 1_000_000_000)
    }

    private static func copy(_ sample: CMSampleBuffer, at time: CMTime) throws -> CMSampleBuffer {
        try CMSampleBuffer(copying: sample, withNewTiming: [
            CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid),
        ])
    }
}

@MainActor
private final class VideoSegment: NSObject, @preconcurrency SCStreamOutput {
    private let stream: SCStream
    private let clip: ClipWriter
    private let width: Int
    private let height: Int
    private var launch: Task<Void, any Error>?
    var accepting = true
    var hasFrame: Bool { clip.hasFrame }

    init(_ request: CaptureRequest, url: URL, opened: UInt64) throws {
        width = request.configuration.width + request.configuration.width % 2
        height = request.configuration.height + request.configuration.height % 2
        stream = SCStream(filter: request.filter, configuration: Self.configure(request, width: width, height: height),
                          delegate: nil)
        clip = try ClipWriter(url: url, width: width, height: height, opened: opened)
        super.init()
    }

    private static func configure(_ request: CaptureRequest, width: Int, height: Int) -> SCStreamConfiguration {
        let config = request.configuration
        config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.width = width
        config.height = height
        return config
    }

    func start() async throws {
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: .main)
        let task = Task { try await stream.startCapture() }
        launch = task
        do {
            try await task.value
        } catch {
            clip.cancel()
            throw error
        }
    }

    func follow(_ request: CaptureRequest) async throws {
        guard let launch else { return }
        try await launch.value
        guard accepting else { return }
        let config = Self.configure(request, width: width, height: height)
        try await stream.updateContentFilter(request.filter)
        try await stream.updateConfiguration(config)
    }

    func finish(at clock: UInt64) async throws -> VideoClip? {
        accepting = false
        guard let launch else { return nil }
        try await launch.value
        let stop = Result { try stream.removeStreamOutput(self, type: .screen) }
        try await stream.stopCapture()
        try stop.get()
        return try await clip.finish(at: clock)
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer,
                of outputType: SCStreamOutputType) {
        guard outputType == .screen, accepting, sample.isValid, sample.imageBuffer != nil,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let status = attachments.first?[.status] as? Int, status == SCFrameStatus.complete.rawValue
        else { return }
        clip.append(sample)
    }
}
