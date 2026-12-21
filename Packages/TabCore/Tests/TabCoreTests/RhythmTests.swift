import Foundation
import Testing
@testable import TabCore

@Suite struct BeatGridTests {
    @Test func stepDurationAndIndexing() {
        let grid = BeatGrid(bpm: 120, offset: 0.5, stepsPerBeat: 4)
        #expect(grid.beatDuration == 0.5)
        #expect(grid.stepDuration == 0.125)
        #expect(grid.stepsPerMeasure == 16)
        #expect(grid.gridIndex(for: 0.5) == 0)
        #expect(grid.gridIndex(for: 0.56) == 0)
        #expect(grid.gridIndex(for: 0.57) == 1)
        #expect(grid.gridIndex(for: 0.4) == -1)
        #expect(abs(grid.time(forGridIndex: 8) - 1.5) < 1e-9)
    }

    @Test func quantizeSnapsToNearestStep() {
        let grid = BeatGrid(bpm: 100, offset: 0)
        let step = grid.stepDuration // 0.15
        #expect(abs(grid.quantize(step * 3 + 0.02) - step * 3) < 1e-9)
        #expect(abs(grid.quantize(step * 3 - 0.07) - step * 3) < 1e-9)
        #expect(grid.quantizedSteps(forDuration: 0.01) == 1)
        #expect(grid.quantizedSteps(forDuration: step * 4.2) == 4)
    }
}

@Suite struct VariableTempoTests {
    /// Eighth notes with a bass on beats 1 and 3, by a player who slows down and speeds up again.
    private func rubato() -> (beats: [Double], notes: [NoteEvent]) {
        var beats = [1.0]
        for i in 0..<63 { beats.append(beats[i] + 0.75 * (1 + 0.12 * sin(Double(i) / 9))) }
        var notes: [NoteEvent] = []
        for i in 0..<63 {
            let half = (beats[i] + beats[i + 1]) / 2
            let pitch = i % 4 == 0 ? 40 : i % 2 == 0 ? 47 : 59
            notes.append(NoteEvent(start: beats[i], end: beats[i] + 0.6, pitch: pitch))
            notes.append(NoteEvent(start: half, end: half + 0.4, pitch: 64, amplitude: 0.5))
        }
        return (beats, notes)
    }

    @Test func gridFollowsTheGivenBeats() {
        let grid = BeatGrid(bpm: 60, beatTimes: [1, 2, 4, 5], stepsPerBeat: 4)
        #expect(grid.offset == 1)
        #expect(grid.time(forGridIndex: 4) == 2)
        #expect(grid.time(forGridIndex: 6) == 3) // middle of the long beat
        #expect(grid.gridIndex(for: 3) == 6)
        #expect(grid.quantize(3.1) == 3)
        // Outside the beats it goes on at the typical tempo.
        #expect(grid.time(forGridIndex: -4) == 0)
        #expect(grid.time(forGridIndex: 16) == 6)
        #expect(grid.gridIndex(for: 7) == 20)
        for index in -8...24 { #expect(grid.gridIndex(for: grid.time(forGridIndex: index)) == index) }
    }

    @Test func evenBeatsMatchTheFixedGrid() {
        let fixed = BeatGrid(bpm: 120, offset: 0.25)
        let beats = BeatGrid(bpm: 120, beatTimes: (0..<9).map { 0.25 + Double($0) * 0.5 })
        for step in -10...60 {
            #expect(abs(fixed.time(forGridIndex: step) - beats.time(forGridIndex: step)) < 1e-9)
            #expect(fixed.gridIndex(for: Double(step) * 0.13) == beats.gridIndex(for: Double(step) * 0.13))
        }
    }

    @Test func trackerFollowsAPlayerWhoseTempoVaries() {
        let (beats, notes) = rubato()
        let tracked = BeatTracker().beats(for: notes, bpm: 80)
        for beat in beats.dropLast() {
            let nearest = tracked.map { abs($0 - beat) }.min() ?? 9
            #expect(nearest < 0.04, "beat at \(beat) is off by \(nearest)")
        }
        // Starts on a downbeat, which has the low E.
        let grid = BeatGrid(bpm: 80, beatTimes: tracked)
        #expect(grid.gridIndex(for: beats[0]).isMultiple(of: grid.stepsPerMeasure))
    }

    @Test func trackerNeedsEnoughNotes() {
        #expect(BeatTracker().beats(for: [], bpm: 100).isEmpty)
        #expect(BeatTracker().beats(for: [NoteEvent(start: 0, end: 1, pitch: 40)], bpm: 100).isEmpty)
    }
}

@Suite struct TempoEstimatorTests {
    /// Deterministic pseudo-random jitter.
    private func jitter(_ i: Int, amount: Double) -> Double {
        let x = sin(Double(i) * 12.9898) * 43758.5453
        return (x - floor(x) - 0.5) * 2 * amount
    }

    @Test(arguments: [72.0, 96.0, 110.0, 128.0, 150.0])
    func recoversTempoOfQuarterNotes(bpm: Double) throws {
        let period = 60 / bpm
        let onsets = (0..<32).map { 0.37 + Double($0) * period + jitter($0, amount: 0.01) }
        let estimate = try #require(TempoEstimator().estimate(onsets: onsets))
        #expect(abs(estimate.bpm - bpm) < 2, "estimated \(estimate.bpm) for \(bpm)")
        // Offset lands on a beat: distance from first onset to offset is ~ a multiple of the period.
        let phase = (onsets[0] - estimate.offset).truncatingRemainder(dividingBy: period)
        #expect(min(phase, period - phase) < 0.03)
        #expect(estimate.offset <= onsets[0] + 1e-6)
    }

    @Test func eighthNotesResolveToMusicalTempoNotDoubleTime() throws {
        // 100 BPM eighths: autocorrelation is equally strong at 100 and 200 BPM; the prior picks 100.
        let onsets = (0..<48).map { Double($0) * 0.3 }
        let estimate = try #require(TempoEstimator().estimate(onsets: onsets))
        #expect(abs(estimate.bpm - 100) < 2, "got \(estimate.bpm)")
    }

    /// Broken chords, `step` seconds apart: a bass note, then up the strings and back down.
    private func brokenChords(step: Double, bassEvery: Int) -> [NoteEvent] {
        (0..<128).map { i in
            let time = 0.5 + Double(i) * step + jitter(i, amount: 0.008)
            let place = i % bassEvery
            return NoteEvent(start: time, end: time + 1, pitch: place == 0 ? 45 : 57 + 3 * min(place, bassEvery - place))
        }
    }

    @Test(arguments: [4, 8])
    func evenPickingWithBassOnEverySecondBeatIsHalfTempo(bassEvery: Int) throws {
        let notes = brokenChords(step: 60 / 140.0, bassEvery: bassEvery)
        let estimate = try #require(TempoEstimator().estimate(notes: notes))
        #expect(abs(estimate.bpm - 70) < 1, "got \(estimate.bpm)")
        #expect(estimate.offset <= notes[0].start + 0.02)
        // The bass is on the beat.
        let beats = (notes[0].start - estimate.offset) / (60 / estimate.bpm)
        #expect(abs(beats - beats.rounded()) < 0.05)
    }

    @Test func fastTempoIsKeptWithoutAlternatingBass() throws {
        // Bass on every third beat (a fast waltz) gives no reason to halve.
        let waltz = try #require(TempoEstimator().estimate(notes: brokenChords(step: 60 / 150.0, bassEvery: 3)))
        #expect(abs(waltz.bpm - 150) < 2, "got \(waltz.bpm)")
    }

    @Test func fastTempoIsKeptWhenBeatsAreSubdivided() throws {
        // 140 BPM with bass on beats 1 and 3, and eighth notes in between: a real fast tempo.
        let notes = brokenChords(step: 60 / 140.0, bassEvery: 4)
        let between = (0..<127).map {
            NoteEvent(start: 0.5 + (Double($0) + 0.5) * 60 / 140, end: 0.5 + (Double($0) + 1) * 60 / 140, pitch: 72, amplitude: 0.4)
        }
        let estimate = try #require(TempoEstimator().estimate(notes: notes + between))
        #expect(abs(estimate.bpm - 140) < 2, "got \(estimate.bpm)")
    }

    @Test func tooFewOnsetsGivesNil() {
        #expect(TempoEstimator().estimate(onsets: [0, 0.5, 1.0]) == nil)
    }
}

@Suite struct NoteGrouperTests {
    @Test func groupsNearlySimultaneousNotesIntoChords() {
        let grid = BeatGrid(bpm: 120, offset: 0) // 0.125 s steps
        let notes = [
            NoteEvent(start: 0.00, end: 0.5, pitch: 40),
            NoteEvent(start: 0.02, end: 0.5, pitch: 47),
            NoteEvent(start: 0.01, end: 0.5, pitch: 52),
            NoteEvent(start: 0.50, end: 1.0, pitch: 55),
        ]
        let slices = NoteGrouper.slices(for: notes, grid: grid)
        #expect(slices.count == 2)
        #expect(slices[0].notes.map(\.pitch) == [52, 47, 40]) // high to low
        #expect(slices[0].gridIndex == 0)
        #expect(slices[1].gridIndex == 4)
    }

    @Test func mergesDuplicatePitchesKeepingLouder() {
        let grid = BeatGrid(bpm: 120)
        let notes = [
            NoteEvent(start: 0, end: 1, pitch: 60, amplitude: 0.3),
            NoteEvent(start: 0.01, end: 1, pitch: 60, amplitude: 0.9),
        ]
        let slices = NoteGrouper.slices(for: notes, grid: grid)
        #expect(slices.count == 1)
        #expect(slices[0].notes.count == 1)
        #expect(slices[0].notes[0].amplitude == 0.9)
    }
}

@Suite struct InstrumentTests {
    @Test func positionsForPitchInStandardTuning() {
        let guitar = Instrument(tuning: .standard, capo: 0, fretCount: 22)
        // E4 (64): open high e, B string fret 5, G fret 9, D fret 14, A fret 19 (low E would need 24)
        let positions = guitar.positions(for: 64)
        #expect(positions == [
            TabPosition(string: 0, fret: 0), TabPosition(string: 1, fret: 5), TabPosition(string: 2, fret: 9),
            TabPosition(string: 3, fret: 14), TabPosition(string: 4, fret: 19),
        ])
        #expect(guitar.positions(for: 39).isEmpty) // below low E
        #expect(guitar.pitchRange == 40...86)
    }

    @Test func capoShiftsFretsAndRange() {
        let guitar = Instrument(tuning: .standard, capo: 2, fretCount: 22)
        #expect(guitar.positions(for: 40).isEmpty)
        #expect(guitar.positions(for: 42).contains(TabPosition(string: 5, fret: 0)))
        #expect(guitar.pitch(at: TabPosition(string: 5, fret: 3)) == 45)
        #expect(guitar.maxRelativeFret == 20)
    }

    @Test func stringLabels() {
        #expect(Tuning.standard.stringLabels == ["e", "B", "G", "D", "A", "E"])
        #expect(Tuning.dropD.stringLabels == ["E", "B", "G", "D", "A", "D"])
    }

    @Test func pitchNames() {
        #expect(PitchName.name(for: 60) == "C4")
        #expect(PitchName.name(for: 40) == "E2")
        #expect(PitchName.name(for: 61, withOctave: false) == "C#")
        #expect(abs(PitchName.frequency(for: 69) - 440) < 1e-9)
        #expect(abs(PitchName.midi(for: 82.4069) - 40) < 1e-3)
    }
}

@Suite struct AudioSignalTests {
    @Test func downmixAveragesChannels() {
        let signal = AudioSignal(channels: [[1, 0, -1], [0, 1, 1]], sampleRate: 10)
        #expect(signal.downmixedToMono().channels == [[0.5, 0.5, 0]])
        #expect(signal.duration == 0.3)
        #expect(signal.withChannelCount(2) == signal)
        #expect(AudioSignal(mono: [1, 2], sampleRate: 1).withChannelCount(2).channels == [[1, 2], [1, 2]])
        #expect(signal.peak == 1)
    }
}
