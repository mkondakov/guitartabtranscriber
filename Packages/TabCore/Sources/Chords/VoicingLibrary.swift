import Foundation
import TabCore

/// Playable shapes for a chord on an instrument.
///
/// Instruments tuned like a guitar (any capo, or all strings lowered equally) use the common open
/// and barre shapes. Other tunings get shapes from a search. Instruments with fewer than five
/// strings get none.
public struct VoicingLibrary: Sendable {
    public let instrument: Instrument

    public init(instrument: Instrument) { self.instrument = instrument }

    /// Semitones between how a shape is named and how it sounds: the capo, plus the detuning if all
    /// strings are shifted equally from standard.
    public static func transposition(of instrument: Instrument) -> Int { instrument.capo + (uniformDetuning(instrument) ?? 0) }

    private static func uniformDetuning(_ instrument: Instrument) -> Int? {
        let standard = Tuning.standard.strings
        guard instrument.tuning.stringCount == standard.count else { return nil }
        let shifts = Set(zip(instrument.tuning.strings, standard).map { $0 - $1 })
        return shifts.count == 1 ? shifts.first : nil
    }

    /// - Parameter chord: as it sounds.
    public func voicings(for chord: Chord) -> [ChordVoicing] {
        guard instrument.tuning.stringCount >= 5 else { return [] }
        let shapes = Self.uniformDetuning(instrument) != nil
            ? Self.commonShapes(for: chord.transposed(by: -Self.transposition(of: instrument)))
            : searchShapes(for: chord)
        return shapes.filter { ($0.frets.compactMap { $0 }.max() ?? 0) <= instrument.maxRelativeFret }
    }

    /// Picks the shape that contains the most of what is played.
    /// - Parameters:
    ///   - notes: notes under this chord.
    ///   - songNotes: notes under every occurrence of the chord, so repeats tend to share a shape.
    ///   - preferredFret: neck position to stay near; nil prefers the nut.
    public func voicing(for chord: Chord, notes: [NoteEvent], songNotes: [NoteEvent] = [], preferredFret: Int? = nil) -> ChordVoicing? {
        func coverage(_ voicing: ChordVoicing, _ notes: [NoteEvent]) -> Double {
            let total = notes.reduce(0) { $0 + Double($1.amplitude) }
            guard total > 0 else { return 0 }
            let pitches = Set(voicing.positions.map(instrument.pitch(at:)))
            return notes.reduce(0) { $0 + (pitches.contains($1.pitch) ? Double($1.amplitude) : 0) } / total
        }
        func score(_ voicing: ChordVoicing) -> Double {
            coverage(voicing, notes) + 0.5 * coverage(voicing, songNotes) - 0.04 * Double(abs(voicing.lowestFret - (preferredFret ?? 0)))
        }
        // First wins ties: shapes are listed most common first.
        var best: (voicing: ChordVoicing, score: Double)?
        for voicing in voicings(for: chord) {
            let value = score(voicing)
            if value > (best?.score ?? -.infinity) + 1e-9 { best = (voicing, value) }
        }
        return best?.voicing
    }

    // MARK: - Standard shapes (written lowest string first)

    private static let openShapes: [String: [String]] = [
        "C": ["x32010"], "C7": ["x32310"], "Cmaj7": ["x32000"], "Csus2": ["x30013"],
        "D": ["xx0232"], "Dm": ["xx0231"], "D7": ["xx0212"], "Dmaj7": ["xx0222"], "Dm7": ["xx0211"],
        "Dsus2": ["xx0230"], "Dsus4": ["xx0233"], "D5": ["xx023x"],
        "E": ["022100"], "Em": ["022000"], "E7": ["020100"], "Em7": ["020000"], "Emaj7": ["021100"], "Esus4": ["022200"], "Esus2": ["024400"], "E5": ["022xxx"],
        "Fmaj7": ["xx3210"], "Fsus2": ["xx3013"],
        "G": ["320003", "320033"], "G7": ["320001"], "Gmaj7": ["320002"], "Gsus4": ["330013"], "Gsus2": ["3x0233"],
        "A": ["x02220"], "Am": ["x02210"], "A7": ["x02020"], "Am7": ["x02010"], "Amaj7": ["x02120"],
        "Asus2": ["x02200"], "Asus4": ["x02230"], "A5": ["x022xx"],
        "B7": ["x21202"], "Bm7": ["x20202"],
    ]
    /// Movable shapes with the root on the lowest string (fret 0 = root).
    private static let eShapes: [ChordQuality: String] = [
        .major: "022100", .minor: "022000", .dominant7: "020100", .minor7: "020000", .major7: "0x110x",
        .sus4: "022200", .power: "022xxx", .augmented: "032110",
    ]
    /// Movable shapes with the root on the second-lowest string.
    private static let aShapes: [ChordQuality: String] = [
        .major: "x02220", .minor: "x02210", .dominant7: "x02020", .minor7: "x02010", .major7: "x02120",
        .sus2: "x02200", .sus4: "x02230", .power: "x022xx", .diminished: "x0121x", .halfDiminished: "x0101x", .augmented: "x03221",
    ]

    private static func parse(_ shape: String, shift: Int = 0) -> ChordVoicing {
        ChordVoicing(frets: shape.reversed().map { $0.wholeNumberValue.map { $0 + shift } })
    }

    static func commonShapes(for chord: Chord) -> [ChordVoicing] {
        var result = (openShapes[chord.name] ?? []).map { parse($0) }
        var movable: [ChordVoicing] = []
        for (shapes, openRoot) in [(eShapes, 4), (aShapes, 9)] {
            guard let shape = shapes[chord.quality] else { continue }
            let fret = (chord.root - openRoot + 12) % 12
            movable += [fret, fret + 12].map { parse(shape, shift: $0) }
        }
        movable.sort { $0.lowestFret < $1.lowestFret }
        for voicing in movable where !result.contains(voicing) { result.append(voicing) }
        return result
    }

    // MARK: - Search for other tunings

    private func searchShapes(for chord: Chord) -> [ChordVoicing] {
        let tones = Set(chord.pitchClasses)
        // The fifth may be left out of four-note chords.
        let required = chord.quality.intervals.count > 3 ? tones.subtracting([(chord.root + 7) % 12]) : tones
        let n = instrument.tuning.stringCount
        var found: [ChordVoicing: Double] = [:]

        for base in 1...9 {
            let options = (0..<n).map { string -> [Int] in
                ([0] + Array(base...(base + 3))).filter { tones.contains((instrument.openPitch(ofString: string) + $0) % 12) }
            }
            var frets = [Int?](repeating: nil, count: n)
            // Walk from the lowest string up: mute until the root, then every string sounds.
            func extend(_ string: Int) {
                if string < 0 {
                    if let cost = cost(frets, root: chord.root, required: required) { found[ChordVoicing(frets: frets)] = cost }
                    return
                }
                for fret in options[string] {
                    if frets.allSatisfy({ $0 == nil }), (instrument.openPitch(ofString: string) + fret) % 12 != chord.root { continue }
                    frets[string] = fret
                    extend(string - 1)
                    frets[string] = nil
                }
                if frets.allSatisfy({ $0 == nil }) { extend(string - 1) }
            }
            extend(n - 1)
        }
        return found.sorted { ($0.value, $0.key.description) < ($1.value, $1.key.description) }.prefix(12).map(\.key)
    }

    /// Nil if the shape is incomplete, has another note below the root, or needs more than four fingers.
    private func cost(_ frets: [Int?], root: Int, required: Set<Int>) -> Double? {
        let sounding = frets.enumerated().compactMap { string, fret in fret.map { (string, $0) } }
        let pitches = sounding.map { instrument.openPitch(ofString: $0.0) + $0.1 }
        guard sounding.count >= 4, pitches.min()! % 12 == root, required.isSubset(of: pitches.map { $0 % 12 }) else { return nil }
        let fretted = sounding.map(\.1).filter { $0 > 0 }
        guard let low = fretted.min(), let high = fretted.max() else { return 0 }
        let canBarre = !sounding.contains { $0.1 == 0 }
        let fingers = canBarre ? 1 + fretted.filter { $0 > low }.count : fretted.count
        guard fingers <= 4 else { return nil }
        return Double(low) + Double(high - low) + 0.5 * Double(fingers) - 0.8 * Double(sounding.count)
    }
}
