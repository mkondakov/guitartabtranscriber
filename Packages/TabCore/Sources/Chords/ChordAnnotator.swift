import Foundation
import TabCore

public struct ChordSettings: Hashable, Sendable, Codable {
    public var isEnabled = false
    public var changeRate = ChordChangeRate.perHalfBar

    public init(isEnabled: Bool = false, changeRate: ChordChangeRate = .perHalfBar) {
        self.isEnabled = isEnabled
        self.changeRate = changeRate
    }
}

/// Detects chords and picks a shape for each.
public enum ChordAnnotator {
    /// - Parameter preferredFret: neck position the tab is written for; nil = near the nut.
    public static func annotate(_ notes: [NoteEvent], grid: BeatGrid, instrument: Instrument, settings: ChordSettings,
                                preferredFret: Int? = nil) -> [ChordSpan] {
        guard settings.isEnabled else { return [] }
        let segments = ChordDetector(changeRate: settings.changeRate).detect(notes, grid: grid)
        let library = VoicingLibrary(instrument: instrument)
        let transposition = VoicingLibrary.transposition(of: instrument)
        let sorted = notes.sorted { $0.start < $1.start }
        let bySegment = segments.map { segment in
            let steps = (segment.beats.lowerBound * grid.stepsPerBeat)..<(segment.beats.upperBound * grid.stepsPerBeat)
            return sorted.filter { steps.contains(grid.gridIndex(for: $0.start)) }
        }
        var byChord: [Chord: [NoteEvent]] = [:]
        for (segment, notes) in zip(segments, bySegment) { byChord[segment.chord, default: []] += notes }

        var spans = zip(segments, bySegment).map { segment, notes in
            let index = segment.beats.lowerBound * grid.stepsPerBeat
            let gridTime = grid.time(forGridIndex: index)
            // Line up with the first note when it is close to the beat.
            let start = notes.first.map { abs($0.start - gridTime) < grid.beatDuration / 2 ? $0.start : gridTime } ?? gridTime
            return ChordSpan(
                start: max(0, start),
                end: grid.time(forGridIndex: segment.beats.upperBound * grid.stepsPerBeat),
                gridIndex: index,
                chord: segment.chord,
                name: segment.chord.transposed(by: -transposition).name,
                voicing: library.voicing(for: segment.chord, notes: notes, songNotes: byChord[segment.chord] ?? [], preferredFret: preferredFret)
            )
        }
        for i in spans.indices.dropLast() { spans[i].end = min(spans[i].end, spans[i + 1].start) }
        return spans
    }
}
