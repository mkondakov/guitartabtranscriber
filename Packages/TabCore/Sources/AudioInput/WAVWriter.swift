import AVFoundation
import Foundation
import TabCore

/// Writes an AudioSignal to a 32-bit float WAV file (used to save the isolated guitar stem).
public enum WAVWriter {
    public static func write(_ buffer: AudioSignal, to url: URL) throws {
        let channels = AVAudioChannelCount(buffer.channelCount)
        guard
            let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: buffer.sampleRate, channels: channels, interleaved: false),
            let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(buffer.frameCount))
        else { throw TabCoreError.decodingFailed("cannot create WAV buffer") }
        pcm.frameLength = AVAudioFrameCount(buffer.frameCount)
        for c in 0..<buffer.channelCount {
            buffer.channels[c].withUnsafeBufferPointer { src in
                pcm.floatChannelData![c].update(from: src.baseAddress!, count: buffer.frameCount)
            }
        }
        try? FileManager.default.removeItem(at: url)
        let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        try file.write(from: pcm)
    }
}

/// Simple test-signal generator.
public enum SignalGenerator {
    /// A plucked-string-like tone: fundamental plus decaying harmonics with an exponential envelope.
    public static func pluck(midi: Int, duration: Double, sampleRate: Double, amplitude: Float = 0.5) -> [Float] {
        let frequency = PitchName.frequency(for: Double(midi))
        let count = Int(duration * sampleRate)
        return (0..<count).map { i in
            let t = Double(i) / sampleRate
            let envelope = exp(-3 * t / max(duration, 0.01)) * min(1, t * 200)
            var value = 0.0
            for h in 1...4 { value += sin(2 * .pi * frequency * Double(h) * t) / Double(h * h) }
            return Float(value * envelope) * amplitude
        }
    }

    public static func sine(frequency: Double, duration: Double, sampleRate: Double, amplitude: Float = 0.5) -> [Float] {
        (0..<Int(duration * sampleRate)).map { Float(sin(2 * .pi * frequency * Double($0) / sampleRate)) * amplitude }
    }

    /// Renders a sequence of notes (MIDI pitch, start, duration) by mixing plucks.
    public static func render(notes: [(pitch: Int, start: Double, duration: Double)], sampleRate: Double, tail: Double = 0.5) -> [Float] {
        let total = (notes.map { $0.start + $0.duration }.max() ?? 0) + tail
        var out = [Float](repeating: 0, count: Int(total * sampleRate))
        for note in notes {
            let samples = pluck(midi: note.pitch, duration: note.duration, sampleRate: sampleRate, amplitude: 0.3)
            let offset = Int(note.start * sampleRate)
            for (i, s) in samples.enumerated() where offset + i < out.count { out[offset + i] += s }
        }
        return out
    }
}
