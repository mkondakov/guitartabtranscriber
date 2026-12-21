import Chords
import Foundation
import TabCore

/// Settings that turn note events into a tab. Changing these only re-runs this cheap step,
/// not the neural models.
public struct ArrangementSettings: Hashable, Sendable, Codable {
    public var instrument = Instrument()
    public var strategy: FingeringStrategy = .lowestPosition
    /// Box start for `.fixedPosition`.
    public var anchorFret = 5
    public var constraints = FingeringConstraints()
    /// Fixed tempo; nil = estimate from onsets.
    public var bpm: Double?
    public var stepsPerBeat = 4
    public var beatsPerMeasure = 4
    /// Notes quieter than this are ignored (0...1).
    public var minimumAmplitude: Float = 0
    /// Notes shorter than this are ignored (seconds).
    public var minimumDuration: TimeInterval = 0
    /// Optional chord guessing (off by default).
    public var chords = ChordSettings()
    /// Optional removal of unrealistic far-away notes (off by default).
    public var simplification = SimplificationSettings()
    /// Write the song as a steady picking pattern in eighth notes: the main note of each eighth, plus
    /// the bass on beats 1 and 3 (off by default).
    public var evenPicking = false
    /// Grid steps per beat in the tab.
    public var tabStepsPerBeat: Int { evenPicking ? min(2, stepsPerBeat) : stepsPerBeat }

    public init() {}
}

public enum TabArranger {
    public static let fallbackBPM = 120.0

    /// Beat grid from the settings, or from tempo estimation on the onsets.
    public static func grid(for notes: [NoteEvent], settings: ArrangementSettings) -> BeatGrid {
        let firstOnset = notes.map(\.start).min() ?? 0
        if let bpm = settings.bpm {
            // Put a downbeat on the first note.
            return BeatGrid(bpm: bpm, offset: firstOnset, stepsPerBeat: settings.tabStepsPerBeat, beatsPerMeasure: settings.beatsPerMeasure)
        }
        let estimate = TempoEstimator().estimate(notes: notes)
        if let estimate {
            // Follow the player: hardly anyone keeps an even tempo through a song.
            let beats = BeatTracker().beats(for: notes, bpm: estimate.bpm, beatsPerMeasure: settings.beatsPerMeasure)
            if !beats.isEmpty {
                return BeatGrid(bpm: Double(beats.count - 1) * 60 / (beats.last! - beats[0]), beatTimes: beats,
                                stepsPerBeat: settings.tabStepsPerBeat, beatsPerMeasure: settings.beatsPerMeasure)
            }
        }
        return BeatGrid(
            bpm: estimate?.bpm ?? fallbackBPM,
            offset: estimate?.offset ?? firstOnset,
            stepsPerBeat: settings.tabStepsPerBeat,
            beatsPerMeasure: settings.beatsPerMeasure
        )
    }

    public static func arrange(_ notes: [NoteEvent], settings: ArrangementSettings) -> Tablature {
        let filtered = notes.filter { $0.amplitude >= settings.minimumAmplitude && $0.duration >= settings.minimumDuration }
        let grid = grid(for: filtered, settings: settings)
        var tab = arrange(filtered, grid: grid, settings: settings)
        guard settings.simplification.isEnabled else { return tab }

        // Removing a note can change the fingering around it, so look again until nothing stands out.
        let simplifier = TabSimplifier(
            maxJump: settings.simplification.maxJump, instrument: settings.instrument, constraints: settings.constraints)
        var kept = filtered
        var removed: [NoteEvent] = []
        for _ in 0..<5 {
            let outliers = simplifier.outliers(in: tab.events)
            if outliers.isEmpty { break }
            removed += kept.filter(outliers.contains)
            kept.removeAll(where: outliers.contains)
            tab = arrange(kept, grid: grid, settings: settings)
        }
        tab.simplifiedNotes = removed.sorted { $0.start < $1.start }
        return tab
    }

    private static func arrange(_ filtered: [NoteEvent], grid: BeatGrid, settings: ArrangementSettings) -> Tablature {
        var slices = NoteGrouper.slices(for: filtered, grid: grid)
        let optimizer = FingeringOptimizer(
            instrument: settings.instrument,
            costModel: settings.strategy.costModel(anchorFret: settings.anchorFret),
            constraints: settings.constraints
        )
        let chords = ChordAnnotator.annotate(
            filtered, grid: grid, instrument: settings.instrument, settings: settings.chords,
            preferredFret: settings.strategy == .fixedPosition ? settings.anchorFret : nil)
        if settings.evenPicking { slices = slices.map { mainNotes(of: $0, chords: chords, grid: grid) } }
        let solution = optimizer.solve(slices, preferred: preferredPositions(slices, chords: chords, grid: grid))

        let events = solution.sliceIndices.indices.map { i in
            let slice = slices[solution.sliceIndices[i]]
            let tabNotes = zip(solution.keptNotes[i], solution.shapes[i].positions).map { TabNote(note: $0, position: $1) }
            return TabEvent(time: slice.time, gridIndex: slice.gridIndex, notes: tabNotes)
        }
        return Tablature(instrument: settings.instrument, grid: grid, events: events, droppedNotes: solution.droppedNotes,
                         chords: PlayedShapes(instrument: settings.instrument, grid: grid).apply(to: chords, events: events))
    }

    /// The loudest note of a slice, preferring chord tones; on every second beat also the bass.
    private static func mainNotes(of slice: NoteGrouper.Slice, chords: [ChordSpan], grid: BeatGrid) -> NoteGrouper.Slice {
        guard slice.notes.count > 1 else { return slice }
        let chord = chords.last { $0.gridIndex <= slice.gridIndex }?.chord
        func weight(_ note: NoteEvent) -> Float {
            guard let chord else { return note.amplitude }
            return note.amplitude * (chord.pitchClasses.contains(note.pitch % 12) ? 1 : 0.7)
        }
        var kept: [NoteEvent] = []
        var rest = slice.notes // high to low
        if slice.gridIndex.isMultiple(of: 2 * grid.stepsPerBeat), let bass = rest.popLast() { kept.append(bass) }
        if let main = rest.max(by: { weight($0) < weight($1) }) { kept.insert(main, at: 0) }
        var result = slice
        result.notes = kept
        result.time = kept.map(\.start).min()!
        return result
    }

    /// Positions of the chord held during each slice, so the tab agrees with the chord shapes.
    private static func preferredPositions(_ slices: [NoteGrouper.Slice], chords: [ChordSpan], grid: BeatGrid) -> [Set<TabPosition>] {
        guard !chords.isEmpty else { return [] }
        var current = -1
        return slices.map { slice in
            while current + 1 < chords.count, chords[current + 1].gridIndex <= slice.gridIndex { current += 1 }
            guard current >= 0, let voicing = chords[current].voicing else { return [] }
            let end = grid.gridIndex(for: chords[current].end + grid.stepDuration / 2)
            return slice.gridIndex < end ? Set(voicing.positions) : []
        }
    }
}
