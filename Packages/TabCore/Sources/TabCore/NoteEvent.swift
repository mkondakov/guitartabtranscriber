import Foundation

/// A transcribed note: what the pitch tracker heard, before any guitar fingering is chosen.
public struct NoteEvent: Hashable, Sendable, Codable {
    /// Onset in seconds from the start of the audio.
    public var start: TimeInterval
    /// Offset in seconds.
    public var end: TimeInterval
    /// MIDI note number (60 = middle C).
    public var pitch: Int
    /// Mean activation in 0...1, used as velocity.
    public var amplitude: Float
    /// Optional pitch-bend curve in 1/3-semitone steps, evenly spaced over the note.
    public var pitchBends: [Int]?

    public init(start: TimeInterval, end: TimeInterval, pitch: Int, amplitude: Float = 0.8, pitchBends: [Int]? = nil) {
        self.start = start
        self.end = end
        self.pitch = pitch
        self.amplitude = amplitude
        self.pitchBends = pitchBends
    }

    public var duration: TimeInterval { max(0, end - start) }
    public var velocity: Int { max(1, min(127, Int((amplitude * 127).rounded()))) }
}

public enum PitchName {
    private static let sharpNames = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]

    /// "E2", "C#4" … using scientific pitch notation (MIDI 60 = C4).
    public static func name(for midi: Int, withOctave: Bool = true) -> String {
        let pc = ((midi % 12) + 12) % 12
        let octave = midi / 12 - 1
        return withOctave ? "\(sharpNames[pc])\(octave)" : sharpNames[pc]
    }

    public static func frequency(for midi: Double) -> Double {
        440 * pow(2, (midi - 69) / 12)
    }

    public static func midi(for frequency: Double) -> Double {
        69 + 12 * log2(frequency / 440)
    }
}
