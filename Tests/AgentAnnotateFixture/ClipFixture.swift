@testable import AgentAnnotateKit
import AppKit
import AVFoundation

let secondNanoseconds: UInt64 = 1_000_000_000

func clock(_ seconds: Double) -> UInt64 { UInt64((seconds * Double(secondNanoseconds)).rounded()) }

@MainActor
enum ClipFixture {
    static func frame(at seconds: Double, shade: UInt8) throws -> CMSampleBuffer {
        var buffer: CVPixelBuffer?
        guard CVPixelBufferCreate(nil, 64, 64, kCVPixelFormatType_32BGRA,
                                  [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer) == kCVReturnSuccess,
              let buffer else { throw VoiceFailure(message: "Could not allocate a synthetic movie frame") }
        CVPixelBufferLockBaseAddress(buffer, [])
        if let pixels = CVPixelBufferGetBaseAddress(buffer) { memset(pixels, Int32(shade), CVPixelBufferGetDataSize(buffer)) }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        let format = try CMVideoFormatDescription(imageBuffer: buffer)
        return try CMSampleBuffer(imageBuffer: buffer, formatDescription: format, sampleTiming: CMSampleTimingInfo(
            duration: .invalid, presentationTimeStamp: CMTime(value: CMTimeValue(clock(seconds)), timescale: 1_000_000_000),
            decodeTimeStamp: .invalid))
    }

    static func loud(in movie: URL) async throws -> [ClosedRange<Double>] {
        let asset = AVURLAsset(url: movie)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            throw VoiceFailure(message: "The movie has no soundtrack")
        }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ])
        reader.add(output)
        reader.startReading()
        var samples: [Int16] = []
        while let next = output.copyNextSampleBuffer() {
            guard let block = next.dataBuffer else { continue }
            samples += try block.dataBytes().withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
        }
        var runs: [ClosedRange<Int>] = []
        for (index, sample) in samples.enumerated() where abs(Int(sample)) > 8_000 {
            if let last = runs.last, index - last.upperBound < 800 {
                runs[runs.count - 1] = last.lowerBound...index
            } else {
                runs.append(index...index)
            }
        }
        return runs.map { Double($0.lowerBound) / VoiceAudio.sampleRate...Double($0.upperBound) / VoiceAudio.sampleRate }
    }

    static func shade(in movie: URL, at seconds: Double) async throws -> Int {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: movie))
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let image = try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image
        guard let color = NSBitmapImageRep(cgImage: image).colorAt(x: 32, y: 32) else {
            throw VoiceFailure(message: "The movie has no frame at \(seconds) s")
        }
        return Int((color.redComponent * 255).rounded())
    }
}

extension SilentVideo {
    @discardableResult
    func addClip(_ name: String, from opened: Double, to closed: Double, frames: [(at: Double, shade: UInt8)]) async throws -> URL {
        let url = directory.appending(path: name)
        let writer = try ClipWriter(url: url, width: 64, height: 64, opened: clock(opened))
        for frame in frames { writer.append(try ClipFixture.frame(at: frame.at, shade: frame.shade)) }
        guard let clip = try await writer.finish(at: clock(closed)) else {
            throw VoiceFailure(message: "The synthetic clip \(name) kept no frame")
        }
        completed.append(clip)
        return url
    }

    func writeFixtureClip(_ name: String) async throws -> URL {
        try await addClip(name, from: 0, to: 1, frames: [(0.1, 40)])
    }
}
