import AVFoundation
import Foundation
import TabCore

/// Decodes the first audio track of any AVFoundation-readable file (wav, aiff, mp3, m4a, flac,
/// mp4, mov, …) to planar Float32 at a requested sample rate and channel count.
///
/// AVAssetReader performs the decode, downmix and resampling in one pass.
public struct MediaDecoder: AudioLoading {
    public init() {}

    public func loadAudio(from source: MediaSource, sampleRate: Double, channels: Int, progress: @escaping ProgressHandler) async throws -> AudioSignal {
        guard case .file(let url) = source else {
            throw TabCoreError.unsupportedSource("MediaDecoder only reads local files")
        }
        return try await decode(url: url, sampleRate: sampleRate, channels: channels, progress: progress)
    }

    public func decode(url: URL, sampleRate: Double, channels: Int, progress: @escaping ProgressHandler = { _ in }) async throws -> AudioSignal {
        let asset = AVURLAsset(url: url)
        let tracks: [AVAssetTrack]
        do {
            tracks = try await asset.loadTracks(withMediaType: .audio)
        } catch {
            throw TabCoreError.decodingFailed("\(url.lastPathComponent): \(error.localizedDescription)")
        }
        guard !tracks.isEmpty else {
            throw TabCoreError.decodingFailed("\(url.lastPathComponent) has no audio track")
        }
        let totalSeconds = (try? await asset.load(.duration).seconds) ?? 0

        let reader = try AVAssetReader(asset: asset)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: channels,
        ]
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw TabCoreError.decodingFailed("reader rejected output settings") }
        reader.add(output)
        guard reader.startReading() else {
            throw TabCoreError.decodingFailed(reader.error?.localizedDescription ?? "unknown error")
        }

        var planar = Array(repeating: [Float](), count: channels)
        if totalSeconds.isFinite && totalSeconds > 0 {
            let expected = Int(totalSeconds * sampleRate) + 1024
            for c in 0..<channels { planar[c].reserveCapacity(expected) }
        }

        while let sampleBuffer = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { continue }
            var length = 0
            var pointer: UnsafeMutablePointer<CChar>?
            let status = CMBlockBufferGetDataPointer(blockBuffer, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length, dataPointerOut: &pointer)
            if status == kCMBlockBufferNoErr, let pointer, CMBlockBufferIsRangeContiguous(blockBuffer, atOffset: 0, length: length) {
                pointer.withMemoryRebound(to: Float.self, capacity: length / 4) { floats in
                    appendInterleaved(floats, count: length / 4, channels: channels, into: &planar)
                }
            } else {
                var data = [Float](repeating: 0, count: length / 4)
                data.withUnsafeMutableBytes { raw in
                    _ = CMBlockBufferCopyDataBytes(blockBuffer, atOffset: 0, dataLength: length, destination: raw.baseAddress!)
                }
                data.withUnsafeBufferPointer { appendInterleaved($0.baseAddress!, count: data.count, channels: channels, into: &planar) }
            }
            if totalSeconds > 0 {
                progress(min(1, Double(planar[0].count) / sampleRate / totalSeconds))
            }
        }
        if reader.status == .failed {
            throw TabCoreError.decodingFailed(reader.error?.localizedDescription ?? "reader failed")
        }
        guard !planar[0].isEmpty else { throw TabCoreError.emptyAudio }
        progress(1)
        return AudioSignal(channels: planar, sampleRate: sampleRate)
    }

    private func appendInterleaved(_ samples: UnsafePointer<Float>, count: Int, channels: Int, into planar: inout [[Float]]) {
        let frames = count / channels
        for c in 0..<channels {
            planar[c].append(contentsOf: (0..<frames).lazy.map { samples[$0 * channels + c] })
        }
    }
}
