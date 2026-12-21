import Foundation
import Testing
@testable import Fingering
import TabCore

private let guitar = Instrument(tuning: .standard, capo: 0, fretCount: 22)

private func slices(_ groups: [[Int]], spacing: Double = 0.5) -> [NoteGrouper.Slice] {
    groups.enumerated().map { i, pitches in
        let t = Double(i) * spacing
        return NoteGrouper.Slice(
            gridIndex: i * 4, time: t,
            notes: pitches.sorted(by: >).map { NoteEvent(start: t, end: t + spacing, pitch: $0) }
        )
    }
}

@Suite struct ShapeEnumeratorTests {
    @Test func everyShapeUsesDistinctStringsAndSoundsTheRightPitches() {
        let pitches = [64, 59, 55] // E4 B3 G3
        let shapes = ShapeEnumerator.shapes(for: pitches, instrument: guitar, constraints: FingeringConstraints())
        #expect(!shapes.isEmpty)
        for shape in shapes {
            #expect(Set(shape.positions.map(\.string)).count == 3)
            #expect(shape.positions.map { guitar.pitch(at: $0) } == pitches)
            #expect(shape.span <= 4)
        }
        // The open-string voicing exists.
        #expect(shapes.contains(ChordShape(positions: [.init(string: 0, fret: 0), .init(string: 1, fret: 0), .init(string: 2, fret: 0)])))
    }

    @Test func respectsMaxFretSpan() {
        // E2 + E4 + G#4: low E open, and high notes; span-limited shapes only.
        let tight = FingeringConstraints(maxFretSpan: 2)
        let shapes = ShapeEnumerator.shapes(for: [68, 52, 41], instrument: guitar, constraints: tight)
        #expect(shapes.allSatisfy { $0.span <= 2 })
    }

    @Test func impossibleChordReturnsNothing() {
        // Two notes only playable on the low E string.
        #expect(ShapeEnumerator.shapes(for: [40, 41], instrument: guitar, constraints: FingeringConstraints()).isEmpty)
        // Out of range.
        #expect(ShapeEnumerator.shapes(for: [30], instrument: guitar, constraints: FingeringConstraints()).isEmpty)
    }
}

@Suite struct FingeringOptimizerTests {
    @Test func lowestPositionPrefersOpenStringsAndFirstPosition() {
        // E minor pentatonic run in open position: E2 G2 A2 B2 D3 E3
        let run = [40, 43, 45, 47, 50, 52].map { [$0] }
        let optimizer = FingeringOptimizer(instrument: guitar, costModel: FingeringStrategy.lowestPosition.costModel())
        let result = optimizer.solve(slices(run))
        #expect(result.shapes.count == 6)
        let maxFret = result.shapes.flatMap(\.positions).map(\.fret).max()!
        #expect(maxFret <= 3)
        #expect(result.shapes[0].positions == [TabPosition(string: 5, fret: 0)])
    }

    @Test func fixedPositionKeepsNotesInTheBox() {
        // A minor pentatonic notes around the 5th fret: A2 C3 D3 E3 G3 A3 C4 D4
        let run = [45, 48, 50, 52, 55, 57, 60, 62].map { [$0] }
        let optimizer = FingeringOptimizer(instrument: guitar, costModel: FingeringStrategy.fixedPosition.costModel(anchorFret: 5))
        let result = optimizer.solve(slices(run))
        let frets = result.shapes.flatMap(\.positions).map(\.fret)
        #expect(frets.allSatisfy { (5...8).contains($0) }, "frets \(frets)")
    }

    @Test func minimalMovementMovesLessThanLowestPosition() {
        // A melody that lowest-position would play by jumping around the nut.
        let melody = [57, 59, 60, 62, 64, 65, 67, 69, 67, 65, 64, 62].map { [$0] }
        func movement(_ strategy: FingeringStrategy) -> Double {
            let shapes = FingeringOptimizer(instrument: guitar, costModel: strategy.costModel()).solve(slices(melody, spacing: 0.15)).shapes
            var total = 0.0
            var last: Double?
            for shape in shapes {
                if let c = shape.centroid {
                    if let l = last { total += abs(c - l) }
                    last = c
                }
            }
            return total
        }
        #expect(movement(.minimalMovement) <= movement(.lowestPosition))
    }

    @Test func chordShapesPicksCompactOpenChord() {
        // Open C major: C3 E3 G3 C4 E4
        let cMajor = [48, 52, 55, 60, 64]
        let optimizer = FingeringOptimizer(instrument: guitar, costModel: FingeringStrategy.chordShapes.costModel())
        let result = optimizer.solve(slices([cMajor]))
        let shape = try! #require(result.shapes.first)
        #expect(shape.span <= 3)
        #expect(shape.stringGaps == 0)
        // Classic voicing: x32010
        let expected: [TabPosition] = [.init(string: 0, fret: 0), .init(string: 1, fret: 1), .init(string: 2, fret: 0), .init(string: 3, fret: 2), .init(string: 4, fret: 3)]
        #expect(Set(shape.positions) == Set(expected))
    }

    @Test func dropsUnplayableNotes() {
        // Out-of-range note and a 7-note cluster on a 6-string guitar.
        let tooLow = NoteGrouper.Slice(gridIndex: 0, time: 0, notes: [NoteEvent(start: 0, end: 1, pitch: 30)])
        let cluster = NoteGrouper.Slice(gridIndex: 4, time: 0.5, notes: (0..<7).map {
            NoteEvent(start: 0.5, end: 1, pitch: 52 + $0 * 3, amplitude: Float($0 + 1) / 10)
        })
        let optimizer = FingeringOptimizer(instrument: guitar, costModel: FingeringStrategy.lowestPosition.costModel())
        let result = optimizer.solve([tooLow, cluster])
        #expect(result.droppedNotes.contains { $0.pitch == 30 })
        #expect(result.droppedNotes.contains { $0.pitch == 52 }) // quietest of the cluster
        #expect(result.shapes.count == 1)
        #expect(result.sliceIndices == [1])
        #expect(result.keptNotes[0].count <= 6)
    }

    /// G2 A3 G3 while an open A7 (x02020) is held: 3x70xx keeps the chord's open G but needs a
    /// stretch from 3 to 7; 3x52xx has the same pitches under one hand.
    @Test func heldChordDoesNotForceAStretch() {
        let a7: Set = [TabPosition(string: 0, fret: 0), TabPosition(string: 1, fret: 2), TabPosition(string: 2, fret: 0),
                       TabPosition(string: 3, fret: 2), TabPosition(string: 4, fret: 0)]
        let input = slices([[59, 52], [43, 57, 55]], spacing: 0.2)
        for preferred in [[], [a7, a7]] {
            let result = FingeringOptimizer(instrument: guitar, costModel: FingeringStrategy.lowestPosition.costModel()).solve(input, preferred: preferred)
            #expect(Set(result.shapes[1].positions) == [TabPosition(string: 5, fret: 3), TabPosition(string: 3, fret: 5), TabPosition(string: 2, fret: 2)])
        }
    }

    @Test func viterbiBeatsGreedyOnContext() {
        // C5 G4 C5 with an expensive hand shift. Greedy (cheapest shape per note) plays
        // G4 at e3 and jumps 8 → 3 → 8; the global optimum keeps the hand at fret 8 (G4 on B8).
        var model = WeightedCostModel()
        model.fretHeight = 0.1
        model.movement = 2
        let optimizer = FingeringOptimizer(instrument: guitar, costModel: model)
        let result = optimizer.solve(slices([[72], [67], [72]]))
        #expect(result.shapes.map { $0.positions[0] } == [
            TabPosition(string: 0, fret: 8), TabPosition(string: 1, fret: 8), TabPosition(string: 0, fret: 8),
        ])
        let greedyCost: Double = 21.9 // shapes 0.8 + 0.3 + 0.8, moves 2 × 5 twice
        #expect(result.totalCost < greedyCost)
    }
}

@Suite struct OpenStringHandTrackingTests {
    @Test func openStringsDoNotLetTheHandTeleport() {
        // F#3 (fret 4 on D) – open G – A3. Without hand tracking, A3 could jump to E17 for free.
        var model = WeightedCostModel()
        model.fretHeight = 0.01
        model.movement = 2
        let optimizer = FingeringOptimizer(instrument: guitar, costModel: model)
        let result = optimizer.solve(slices([[54], [55], [57], [55], [54]]))
        let frets = result.shapes.flatMap(\.positions).map(\.fret).filter { $0 > 0 }
        #expect(frets.max()! - frets.min()! <= 5, "frets \(frets)")
    }
}

@Suite struct TabArrangerTests {
    @Test func arrangeProducesPlayablePitchesOnGrid() {
        var settings = ArrangementSettings()
        settings.bpm = 120
        let notes = [40, 45, 50, 55, 59, 64].enumerated().map { i, p in
            NoteEvent(start: 1.0 + Double(i) * 0.25, end: 1.2 + Double(i) * 0.25, pitch: p)
        }
        let tab = TabArranger.arrange(notes, settings: settings)
        #expect(tab.events.count == 6)
        #expect(tab.grid.bpm == 120)
        #expect(tab.events.map(\.gridIndex) == [0, 2, 4, 6, 8, 10])
        for event in tab.events {
            for note in event.notes { #expect(settings.instrument.pitch(at: note.position) == note.note.pitch) }
        }
        // Open strings: E A D G B e
        #expect(tab.allNotes.allSatisfy { $0.position.fret == 0 })
    }

    /// An open E shape sounds as G# with a capo on 4: same tab as without a capo, and nothing below the capo.
    @Test(arguments: FingeringStrategy.allCases) func capoFretsAreRelativeAndNeverBelowIt(strategy: FingeringStrategy) {
        func arrange(_ pitches: [Int], capo: Int) -> Tablature {
            var settings = ArrangementSettings()
            settings.bpm = 120
            settings.strategy = strategy
            settings.instrument.capo = capo
            return TabArranger.arrange(pitches.map { NoteEvent(start: 0, end: 0.5, pitch: $0) }, settings: settings)
        }
        let openE = [40, 47, 52, 56, 59, 64]
        let plain = arrange(openE, capo: 0), capoed = arrange(openE.map { $0 + 4 }, capo: 4)
        #expect(capoed.allNotes.map(\.position) == plain.allNotes.map(\.position))
        #expect(capoed.allNotes.allSatisfy { $0.position.fret >= 0 && capoed.instrument.pitch(at: $0.position) == $0.note.pitch })
        // The nut's open low E is out of reach behind the capo.
        #expect(arrange([40], capo: 4).droppedNotes.map(\.pitch) == [40])
    }

    @Test func evenPickingKeepsTheBassAndOneNoteAtATime() {
        var settings = ArrangementSettings()
        settings.bpm = 60
        settings.evenPicking = true
        func note(_ start: Double, _ pitch: Int, _ amplitude: Float) -> NoteEvent {
            NoteEvent(start: start, end: start + 0.4, pitch: pitch, amplitude: amplitude)
        }
        let notes = [
            note(0, 45, 0.4), note(0, 57, 0.5), note(0, 64, 0.8), // beat 1: bass and the main note
            note(0.5, 57, 0.4), note(0.52, 60, 0.7),              // one note per eighth
            note(1, 45, 0.3), note(1, 64, 0.8),                   // beat 2 has no bass of its own
            note(2, 52, 0.5), note(2.02, 60, 0.6),                // beat 3
        ]
        let tab = TabArranger.arrange(notes, settings: settings)
        #expect(tab.grid.stepsPerBeat == 2)
        #expect(tab.events.map(\.gridIndex) == [0, 1, 2, 4])
        #expect(tab.events.map { $0.notes.map(\.note.pitch).sorted() } == [[45, 64], [60], [64], [52, 60]])
        settings.evenPicking = false
        #expect(TabArranger.arrange(notes, settings: settings).allNotes.count == notes.count)
    }

    @Test func filtersQuietAndShortNotes() {
        var settings = ArrangementSettings()
        settings.bpm = 100
        settings.minimumAmplitude = 0.3
        settings.minimumDuration = 0.05
        let notes = [
            NoteEvent(start: 0, end: 0.5, pitch: 52, amplitude: 0.8),
            NoteEvent(start: 0.6, end: 1.0, pitch: 55, amplitude: 0.1),
            NoteEvent(start: 1.2, end: 1.21, pitch: 57, amplitude: 0.9),
        ]
        let tab = TabArranger.arrange(notes, settings: settings)
        #expect(tab.allNotes.map(\.note.pitch) == [52])
    }
}
