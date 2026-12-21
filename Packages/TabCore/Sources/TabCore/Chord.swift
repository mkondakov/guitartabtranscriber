import Foundation

public enum ChordQuality: String, CaseIterable, Hashable, Sendable, Codable {
    case major, minor, dominant7, major7, minor7, sus2, sus4, power, diminished, halfDiminished, augmented

    /// Semitones above the root.
    public var intervals: [Int] {
        switch self {
        case .major: [0, 4, 7]
        case .minor: [0, 3, 7]
        case .dominant7: [0, 4, 7, 10]
        case .major7: [0, 4, 7, 11]
        case .minor7: [0, 3, 7, 10]
        case .sus2: [0, 2, 7]
        case .sus4: [0, 5, 7]
        case .power: [0, 7]
        case .diminished: [0, 3, 6]
        case .halfDiminished: [0, 3, 6, 10]
        case .augmented: [0, 4, 8]
        }
    }

    public var suffix: String {
        switch self {
        case .major: ""
        case .minor: "m"
        case .dominant7: "7"
        case .major7: "maj7"
        case .minor7: "m7"
        case .sus2: "sus2"
        case .sus4: "sus4"
        case .power: "5"
        case .diminished: "dim"
        case .halfDiminished: "m7b5"
        case .augmented: "aug"
        }
    }
}

public struct Chord: Hashable, Sendable, Codable, CustomStringConvertible {
    /// Pitch class, 0 = C.
    public var root: Int
    public var quality: ChordQuality

    public init(root: Int, quality: ChordQuality) {
        self.root = ((root % 12) + 12) % 12
        self.quality = quality
    }

    public var pitchClasses: [Int] { quality.intervals.map { (root + $0) % 12 } }
    public func transposed(by semitones: Int) -> Chord { Chord(root: root + semitones, quality: quality) }

    /// Root spelled the way guitarists usually write it (Bb rather than A#, but G#m rather than Abm).
    public var rootSpelling: (step: String, alter: Int) {
        let minorLike = quality.intervals.contains(3)
        switch root {
        case 1: return ("C", 1)
        case 3: return ("E", -1)
        case 6: return ("F", 1)
        case 8: return minorLike ? ("G", 1) : ("A", -1)
        case 10: return ("B", -1)
        default: return (PitchName.name(for: root, withOctave: false), 0)
        }
    }

    public var name: String {
        let (step, alter) = rootSpelling
        return step + (alter > 0 ? "#" : alter < 0 ? "b" : "") + quality.suffix
    }
    public var description: String { name }
}

/// One way to hold a chord: a fret per string (nil = muted), indexed like `Tuning.strings` (0 = highest).
public struct ChordVoicing: Hashable, Sendable, Codable, CustomStringConvertible {
    public var frets: [Int?]

    public init(frets: [Int?]) { self.frets = frets }

    public var positions: [TabPosition] {
        frets.enumerated().compactMap { string, fret in fret.map { TabPosition(string: string, fret: $0) } }
    }
    public var lowestFret: Int { frets.compactMap { $0 }.filter { $0 > 0 }.min() ?? 0 }

    /// Lowest string first, as chords are usually written: "x02210", or "x-10-12-12-12-10" past fret 9.
    public var description: String {
        let parts = frets.reversed().map { $0.map(String.init) ?? "x" }
        return parts.joined(separator: parts.contains { $0.count > 1 } ? "-" : "")
    }
}

/// A chord guessed for a stretch of the song.
public struct ChordSpan: Hashable, Sendable, Codable {
    public var start: TimeInterval
    public var end: TimeInterval
    /// First step on the beat grid.
    public var gridIndex: Int
    /// The chord as it sounds.
    public var chord: Chord
    /// The name to show: the shape being held, so relative to the capo (like the fret numbers).
    public var name: String
    /// Nil if no playable shape is known for the instrument (e.g. bass).
    public var voicing: ChordVoicing?

    public init(start: TimeInterval, end: TimeInterval, gridIndex: Int, chord: Chord, name: String? = nil, voicing: ChordVoicing? = nil) {
        self.start = start
        self.end = end
        self.gridIndex = gridIndex
        self.chord = chord
        self.name = name ?? chord.name
        self.voicing = voicing
    }
}
