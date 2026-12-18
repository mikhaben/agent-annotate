import AVFoundation
import CoreMedia
import ScreenCaptureKit

@MainActor
final class SilentVideo {
    let directory: URL
    private var current: VideoSegment?
    private var stopping: (job: Task<Void, Never>, hasFrame: Bool)?
    var completed: [URL] = []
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

    func start(_ request: CaptureRequest) async throws {
        await stopping?.job.value
        try Task.checkCancellation()
        guard !discarded, current == nil else { return }
        if let failure { throw failure }
        sequence += 1
        let file = directory.appending(path: "\(sequence).mov")
        let segment = try VideoSegment(request, url: file)
        current = segment
        do {
            try await segment.start()
        } catch {
            if current === segment { current = nil }
            throw error
        }
    }

    func pause() {
        guard let segment = current else { return }
        current = nil
        segment.accepting = false
        let job = Task {
            do {
                if let clip = try await segment.finish(), !discarded {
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

    func save(to destination: URL, soundtrack: [Float]? = nil, sampleRate: Double = 16_000) async throws {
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
        for clip in clips {
            let video = AVURLAsset(url: clip)
            guard let source = try await video.loadTracks(withMediaType: .video).first else {
                throw CaptureIssue.noVideo
            }
            let range = try await source.load(.timeRange)
            try track.insertTimeRange(range, of: source, at: end)
            end = CMTimeAdd(end, range.duration)
        }
        if let soundtrack, !soundtrack.isEmpty {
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
        pause()
        if stopping == nil { removeTemporaryFiles() }
    }

    func removeTemporaryFiles() {
        try? FileManager.default.removeItem(at: directory)
    }
}

@MainActor
private final class VideoSegment: NSObject, @preconcurrency SCStreamOutput {
    private let stream: SCStream
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let url: URL
    private var launch: Task<Void, any Error>?
    private(set) var hasFrame = false
    private var streamError: (any Error)?
    var accepting = true

    init(_ request: CaptureRequest, url: URL) throws {
        self.url = url
        let config = request.configuration
        config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.width += config.width % 2
        config.height += config.height % 2
        stream = SCStream(filter: request.filter, configuration: config, delegate: nil)
        writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: config.width,
            AVVideoHeightKey: config.height,
        ])
        input.expectsMediaDataInRealTime = true
        super.init()
        guard writer.canAdd(input) else { throw CaptureIssue.noVideo }
        writer.add(input)
    }

    func start() async throws {
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: .main)
        let task = Task { try await stream.startCapture() }
        launch = task
        do {
            try await task.value
        } catch {
            writer.cancelWriting()
            throw error
        }
    }

    func finish() async throws -> URL? {
        accepting = false
        guard let launch else { return nil }
        try await launch.value
        let stop = Result { try stream.removeStreamOutput(self, type: .screen) }
        try await stream.stopCapture()
        try stop.get()
        if let streamError {
            writer.cancelWriting()
            throw streamError
        }
        guard hasFrame else {
            writer.cancelWriting()
            return nil
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? CaptureIssue.noVideo }
        return url
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer,
                of outputType: SCStreamOutputType) {
        if outputType == .screen { append(sample) }
    }

    private func append(_ sample: CMSampleBuffer) {
        guard accepting, streamError == nil, sample.isValid, sample.imageBuffer != nil,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let status = attachments.first?[.status] as? Int, status == SCFrameStatus.complete.rawValue
        else { return }
        if !hasFrame {
            guard writer.startWriting() else {
                streamError = writer.error ?? CaptureIssue.noVideo
                return
            }
            writer.startSession(atSourceTime: sample.presentationTimeStamp)
            hasFrame = true
        }
        if input.isReadyForMoreMediaData, !input.append(sample) {
            streamError = writer.error ?? CaptureIssue.noVideo
        }
    }
}
