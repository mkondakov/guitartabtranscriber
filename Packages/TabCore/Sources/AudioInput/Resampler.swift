import AVFoundation
import Foundation
import TabCore

/// High-quality sample-rate conversion with AVAudioConverter.
public enum Resampler {
    public static func resample(_ buffer: AudioSignal, to targetRate: Double) throws -> AudioSignal {
        if abs(buffer.sampleRate - targetRate) < 0.5 { return buffer }
        let channels = AVAudioChannelCount(buffer.channelCount)
        guard
            let inFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: buffer.sampleRate, channels: channels, interleaved: false),
            let outFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: targetRate, channels: channels, interleaved: false),
            let converter = AVAudioConverter(from: inFormat, to: outFormat),
            let input = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: AVAudioFrameCount(buffer.frameCount))
        else { throw TabCoreError.decodingFailed("cannot create resampler") }

        converter.sampleRateConverterQuality = AVAudioQuality.max.rawValue
        converter.sampleRateConverterAlgorithm = AVSampleRateConverterAlgorithm_Mastering

        input.frameLength = AVAudioFrameCount(buffer.frameCount)
        for c in 0..<buffer.channelCount {
            buffer.channels[c].withUnsafeBufferPointer { src in
                input.floatChannelData![c].update(from: src.baseAddress!, count: buffer.frameCount)
            }
        }

        let ratio = targetRate / buffer.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameCount) * ratio) + 4096
        guard let output = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: capacity) else {
            throw TabCoreError.decodingFailed("cannot allocate output buffer")
        }

        nonisolated(unsafe) var supplied = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, outStatus in
            if supplied {
                outStatus.pointee = .endOfStream
                return nil
            }
            supplied = true
            outStatus.pointee = .haveData
            return input
        }
        if status == .error { throw TabCoreError.decodingFailed(error?.localizedDescription ?? "conversion failed") }

        let frames = Int(output.frameLength)
        let expected = Int((Double(buffer.frameCount) * ratio).rounded())
        let planar = (0..<buffer.channelCount).map { c -> [Float] in
            var samples = Array(UnsafeBufferPointer(start: output.floatChannelData![c], count: frames))
            // Trim/pad to the exact expected length so durations stay consistent.
            if samples.count > expected { samples.removeLast(samples.count - expected) }
            if samples.count < expected { samples.append(contentsOf: repeatElement(0, count: expected - samples.count)) }
            return samples
        }
        return AudioSignal(channels: planar, sampleRate: targetRate)
    }
}
