import AVFoundation
import Foundation
import Testing
@testable import AudioInput
import TabCore

/// Estimates the dominant frequency by counting positive-going zero crossings.
func zeroCrossingFrequency(_ samples: [Float], sampleRate: Double) -> Double {
    var crossings = 0
    for i in 1..<samples.count where samples[i - 1] < 0 && samples[i] >= 0 { crossings += 1 }
    return Double(crossings) / (Double(samples.count) / sampleRate)
}

private func temporaryURL(_ ext: String) -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("tabcore-\(UUID().uuidString).\(ext)")
}

@Suite struct AudioInputTests {
    @Test func decodesWavWithResampleAndDownmix() async throws {
        let url = temporaryURL("wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let left = SignalGenerator.sine(frequency: 440, duration: 1.5, sampleRate: 44_100)
        let right = SignalGenerator.sine(frequency: 440, duration: 1.5, sampleRate: 44_100)
        try WAVWriter.write(AudioSignal(channels: [left, right], sampleRate: 44_100), to: url)

        let decoded = try await MediaDecoder().decode(url: url, sampleRate: 22_050, channels: 1)
        #expect(decoded.channelCount == 1)
        #expect(decoded.sampleRate == 22_050)
        #expect(abs(decoded.duration - 1.5) < 0.01)
        #expect(abs(zeroCrossingFrequency(decoded.channels[0], sampleRate: 22_050) - 440) < 3)
        // AVFoundation's stereo→mono downmix may sum or average; just check the level is sane.
        #expect(decoded.peak > 0.3 && decoded.peak <= 1.01, "peak \(decoded.peak)")
    }

    @Test func decodesCompressedAAC() async throws {
        let url = temporaryURL("m4a")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 128_000]
        do {
            let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            let samples = SignalGenerator.sine(frequency: 330, duration: 1.0, sampleRate: 44_100)
            let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))!
            pcm.frameLength = pcm.frameCapacity
            samples.withUnsafeBufferPointer { pcm.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
            try file.write(from: pcm)
        }
        let decoded = try await MediaDecoder().decode(url: url, sampleRate: 44_100, channels: 2)
        #expect(decoded.channelCount == 2)
        #expect(abs(decoded.duration - 1.0) < 0.1)
        let middle = Array(decoded.channels[0][4410..<39690])
        #expect(abs(zeroCrossingFrequency(middle, sampleRate: 44_100) - 330) < 3)
    }

    @Test func missingFileThrows() async {
        await #expect(throws: TabCoreError.self) {
            _ = try await MediaDecoder().decode(url: URL(fileURLWithPath: "/nonexistent/file.wav"), sampleRate: 22_050, channels: 1)
        }
    }

    @Test func youtubeSourceIsRejectedByFileDecoder() async {
        await #expect(throws: TabCoreError.self) {
            _ = try await MediaDecoder().loadAudio(from: .youtube(URL(string: "https://youtu.be/x")!), sampleRate: 22_050, channels: 1) { _ in }
        }
    }
}

@Suite struct ResamplerTests {
    @Test func preservesFrequencyAndDuration() throws {
        let input = AudioSignal(mono: SignalGenerator.sine(frequency: 1000, duration: 2, sampleRate: 44_100), sampleRate: 44_100)
        let output = try Resampler.resample(input, to: 22_050)
        #expect(output.sampleRate == 22_050)
        #expect(output.frameCount == 44_100)
        #expect(abs(zeroCrossingFrequency(output.channels[0], sampleRate: 22_050) - 1000) < 2)
    }

    @Test func upsamplesStereo() throws {
        let tone = SignalGenerator.sine(frequency: 220, duration: 1, sampleRate: 22_050)
        let output = try Resampler.resample(AudioSignal(channels: [tone, tone], sampleRate: 22_050), to: 44_100)
        #expect(output.channelCount == 2)
        #expect(output.frameCount == 44_100)
        #expect(abs(zeroCrossingFrequency(output.channels[1], sampleRate: 44_100) - 220) < 2)
    }

    @Test func sameRateIsIdentity() throws {
        let input = AudioSignal(mono: [0.1, 0.2, 0.3], sampleRate: 22_050)
        #expect(try Resampler.resample(input, to: 22_050) == input)
    }
}
