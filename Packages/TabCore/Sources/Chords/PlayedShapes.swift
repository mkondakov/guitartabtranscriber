import Foundation
import TabCore

/// Replaces textbook chord shapes with the ones the finished tab really plays, jazz voicings and
/// alterations included, so the frets above the staff match the frets on it.
public struct PlayedShapes: Sendable {
    public let instrument: Instrument
    public let grid: BeatGrid
    /// Largest fret distance inside a shape.
    public var maxFretSpan = 3

    public init(instrument: Instrument, grid: BeatGrid) {
        self.instrument = instrument
        self.grid = grid
    }

    /// Chords with played shapes and matching names. A chord held for several bars gets a new label
    /// where the hand moves to another position.
    public func apply(to spans: [ChordSpan], events: [TabEvent]) -> [ChordSpan] {
        guard instrument.tuning.stringCount >= 5 else { return spans }
        return spans.flatMap { span -> [ChordSpan] in
            let end = max(span.gridIndex + 1, grid.gridIndex(for: span.end + grid.stepDuration / 2))
            let under = events.filter { (span.gridIndex..<end).contains($0.gridIndex) }

            // Cut at bar lines, then join bars played in the same position.
            var parts: [(from: Int, events: [TabEvent], shape: ChordVoicing?)] = []
            var from = span.gridIndex
            while from < end {
                let bar = Int((Double(from) / Double(grid.stepsPerMeasure)).rounded(.down))
                let to = min(end, (bar + 1) * grid.stepsPerMeasure)
                let inBar = under.filter { (from..<to).contains($0.gridIndex) }
                let shape = playedShape(for: span.chord, events: inBar)
                if let last = parts.last, !moved(from: last.shape, to: shape) {
                    parts[parts.count - 1].events += inBar
                    parts[parts.count - 1].shape = last.shape ?? shape
                } else {
                    parts.append((from, inBar, shape))
                }
                from = to
            }

            return parts.indices.map { i in
                var result = span
                if i > 0 {
                    result.gridIndex = parts[i].from
                    result.start = grid.time(forGridIndex: parts[i].from)
                }
                if i + 1 < parts.count { result.end = grid.time(forGridIndex: parts[i + 1].from) }
                if let shape = playedShape(for: span.chord, events: parts[i].events) {
                    result.voicing = shape
                    result.chord = chord(for: shape, detected: span.chord)
                    result.name = name(of: result.chord, shape: shape, bass: struckBass(parts[i].events))
                } else {
                    result.voicing = commonShape(for: span.chord, events: parts[i].events)
                }
                return result
            }
        }
    }

    private func moved(from old: ChordVoicing?, to new: ChordVoicing?) -> Bool {
        guard let old, let new else { return false }
        return abs(old.lowestFret - new.lowestFret) >= 3 && zip(old.frets, new.frets).contains { $0 != nil && $1 != nil && $0 != $1 }
    }

    /// The dominant grip: what is struck together, joined with everything else the same hand position
    /// allows. Notes that need another grip don't get mixed in.
    /// Nil if fewer than three strings are played, which is too little to call a shape.
    func playedShape(for chord: Chord, events: [TabEvent]) -> ChordVoicing? {
        let tones = Set(chord.pitchClasses)
        func isTone(_ position: TabPosition) -> Bool { tones.contains(instrument.pitch(at: position) % 12) }
        var strikes: [TabPosition: Int] = [:]
        for note in events.flatMap(\.notes) { strikes[note.position, default: 0] += 1 }

        var struck: [[TabPosition: Double]] = []
        var grips: [Set<TabPosition>: Double] = [:]
        for event in events {
            // An alteration has to be struck with other notes or repeated; otherwise it is a passing note.
            let notes = event.notes.filter { isTone($0.position) || strikes[$0.position]! >= 2 || event.notes.count >= 3 }
            guard !notes.isEmpty else { continue }
            // Notes struck together say more about the hand than single melody notes.
            let together = 1 + 0.5 * Double(notes.count - 1)
            var weights: [TabPosition: Double] = [:]
            for note in notes {
                weights[note.position] = Double(note.note.amplitude) * together * (isTone(note.position) ? 1 : 0.6)
            }
            struck.append(weights)
            grips[Set(weights.keys), default: 0] += weights.values.reduce(0, +)
        }

        func order(_ grip: Set<TabPosition>) -> [Int] { grip.map { $0.string * 100 + $0.fret }.sorted() }
        let ranked = grips.sorted { $0.value != $1.value ? $0.value > $1.value : order($0.key).lexicographicallyPrecedes(order($1.key)) }.map(\.key)
        var best: (grip: Set<TabPosition>, score: Double)?
        for seed in ranked {
            var grip = seed
            for other in ranked where canHold(grip.union(other)) { grip.formUnion(other) }
            // What fits only partly was played with another grip, so it counts for less.
            let score = struck.reduce(0) { sum, weights in
                let inside = weights.filter { grip.contains($0.key) }
                return sum + inside.values.reduce(0, +) * Double(inside.count) / Double(weights.count)
            }
            if score > (best?.score ?? 0) + 1e-9 { best = (grip, score) }
        }
        guard let best, best.grip.count >= 3 else { return nil }
        var frets = [Int?](repeating: nil, count: instrument.tuning.stringCount)
        for position in best.grip { frets[position.string] = position.fret }
        return ChordVoicing(frets: frets)
    }

    /// One note per string, within a hand span, with four fingers (a barre counts as one).
    private func canHold(_ grip: Set<TabPosition>) -> Bool {
        guard Set(grip.map(\.string)).count == grip.count else { return false }
        let fretted = grip.map(\.fret).filter { $0 > 0 }
        guard let low = fretted.min(), let high = fretted.max() else { return true }
        let hasOpen = fretted.count < grip.count
        // Open strings belong to grips near the nut, up to shapes like xx0565.
        if high - low > maxFretSpan || (hasOpen && high > 7) { return false }
        return (hasOpen ? fretted.count : 1 + fretted.count { $0 > low }) <= 4
    }

    /// For one or two strings: the most common shape that contains every chord tone played, if any.
    private func commonShape(for chord: Chord, events: [TabEvent]) -> ChordVoicing? {
        let tones = Set(chord.pitchClasses)
        let played = Set(events.flatMap(\.notes).map(\.position).filter { tones.contains(instrument.pitch(at: $0) % 12) })
        guard !played.isEmpty else { return nil }
        return VoicingLibrary(instrument: instrument).voicings(for: chord).first { played.isSubset(of: $0.positions) }
    }

    // MARK: - Names

    /// Suffixes by the tones besides root and fifth.
    private static let suffixes: [Set<Int>: String] = [
        [4, 10]: "7", [4, 11]: "maj7", [3, 10]: "m7", [3, 11]: "m(maj7)",
        [2, 4]: "add9", [2, 3]: "m(add9)", [4, 9]: "6", [3, 9]: "m6", [2, 4, 9]: "6/9",
        [2, 4, 10]: "9", [2, 3, 10]: "m9", [2, 4, 11]: "maj9", [5, 10]: "7sus4", [2, 5, 10]: "9sus4",
        [1, 4, 10]: "7b9", [3, 4, 10]: "7#9", [4, 9, 10]: "13", [3, 5, 10]: "m11",
    ]

    /// The detected chord, unless the shape lacks its root and spells another chord completely.
    func chord(for shape: ChordVoicing, detected: Chord) -> Chord {
        let pitches = shape.positions.map(instrument.pitch(at:))
        let heard = Set(pitches.map { $0 % 12 })
        guard !heard.contains(detected.root), heard.count >= 3, let bass = pitches.min() else { return detected }
        let matches = ChordQuality.allCases.flatMap { quality in (0..<12).map { Chord(root: $0, quality: quality) } }.filter {
            heard.contains($0.root) && heard.isSubset(of: $0.pitchClasses)
                && Set($0.pitchClasses).subtracting(heard).isSubset(of: [($0.root + 7) % 12])
        }
        return matches.first { $0.root == bass % 12 } ?? matches.first ?? detected
    }

    /// The two lowest strings, or an open string ringing as a pedal below the chord.
    private func isBass(_ position: TabPosition) -> Bool {
        position.string >= instrument.tuning.stringCount - 2
            || (position.isOpen && position.string == instrument.tuning.stringCount - 3)
    }

    /// The bass note the thumb plays: the one struck most on the strong beats, if any.
    private func struckBass(_ events: [TabEvent]) -> TabPosition? {
        var weights: [TabPosition: Double] = [:]
        for event in events where event.gridIndex.isMultiple(of: 2 * grid.stepsPerBeat) {
            guard let low = event.notes.min(by: { $0.note.pitch < $1.note.pitch }), isBass(low.position) else { continue }
            weights[low.position, default: 0] += Double(low.note.amplitude)
        }
        return weights.max { ($0.value, $1.key.string) < ($1.value, $0.key.string) }?.key
    }

    /// The chord's name (relative to the capo) with the alterations its shape adds, and the bass
    /// note if another chord tone is played below the root on the two lowest strings.
    func name(of chord: Chord, shape: ChordVoicing, bass struck: TabPosition? = nil) -> String {
        let shift = VoicingLibrary.transposition(of: instrument)
        let written = chord.transposed(by: -shift)
        let base = Set(chord.quality.intervals)
        let added = Set(shape.positions.map { (instrument.pitch(at: $0) - chord.root + 120) % 12 }).subtracting(base)
        var name = written.name
        if !added.isEmpty, base.contains(7), let suffix = Self.suffixes[base.union(added).subtracting([0, 7])] {
            name = String(name.dropLast(chord.quality.suffix.count)) + suffix
        }
        let lowest = shape.positions.min { instrument.pitch(at: $0) < instrument.pitch(at: $1) }
        if let bass = struck ?? lowest, isBass(bass), instrument.pitch(at: bass) % 12 != chord.root {
            name += "/" + Chord(root: instrument.pitch(at: bass) - shift, quality: .major).name
        }
        return name
    }
}
