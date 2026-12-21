import Fingering
import Foundation
import TabCore
import Testing
@testable import Chords

private let grid = BeatGrid(bpm: 120)   // 0.5 s per beat, 2 s per bar
private let openAm = [45, 52, 57, 60, 64], openC = [48, 52, 55, 60, 64], openG = [43, 47, 50, 55, 59, 67], openF = [41, 48, 53, 57, 60, 65]

private func strum(_ pitches: [Int], beat: Double, beats: Double = 1) -> [NoteEvent] {
    pitches.map { NoteEvent(start: beat * 0.5, end: (beat + beats) * 0.5 - 0.02, pitch: $0) }
}
private func bar(_ pitches: [Int], _ bar: Int) -> [NoteEvent] { (0..<4).flatMap { strum(pitches, beat: Double(bar * 4 + $0)) } }
/// Fingerpicked eighth notes, one string at a time, bass first.
private func arpeggio(_ pitches: [Int], bar: Int) -> [NoteEvent] {
    (0..<8).map { i in
        let start = Double(bar) * 2 + Double(i) * 0.25
        return NoteEvent(start: start, end: start + 0.24, pitch: pitches[i % pitches.count])
    }
}
private func names(_ notes: [NoteEvent], _ rate: ChordChangeRate = .perHalfBar) -> [String] {
    ChordDetector(changeRate: rate).detect(notes, grid: grid).map(\.chord.name)
}

@Suite struct ChordDetectorTests {
    @Test(arguments: ChordQuality.allCases) func recognisesEveryQuality(quality: ChordQuality) {
        let chord = Chord(root: 9, quality: quality)
        let notes = bar(quality.intervals.map { 45 + $0 } + [57], 0)
        #expect(ChordDetector().detect(notes, grid: grid).map(\.chord) == [chord])
    }

    @Test func followsAProgression() {
        let segments = ChordDetector().detect(bar(openAm, 0) + bar(openF, 1) + bar(openC, 2) + bar(openG, 3), grid: grid)
        #expect(segments.map(\.chord.name) == ["Am", "F", "C", "G"])
        #expect(segments.map(\.beats) == [0..<4, 4..<8, 8..<12, 12..<16])
    }

    @Test func recognisesArpeggios() {
        #expect(names(arpeggio(openAm, bar: 0) + arpeggio(openC, bar: 1) + arpeggio(openG, bar: 2)) == ["Am", "C", "G"])
    }

    @Test func embellishmentsDoNotCreateChords() {
        // Am where C moves to D and back in one bar, and to B and back in the next.
        let decorated = arpeggio(openAm, bar: 0) + arpeggio([45, 52, 57, 60, 62, 60, 57, 64], bar: 1)
            + arpeggio([45, 52, 60, 59, 57, 60, 64, 57], bar: 2) + arpeggio(openAm, bar: 3)
        #expect(names(decorated, .perBeat) == ["Am"])
    }

    @Test func changeRateLimitsChordsPerBar() {
        let two = (0..<4).flatMap { b in (0..<4).flatMap { strum($0 < 2 ? openAm : openG, beat: Double(b * 4 + $0)) } }
        #expect(names(two, .perHalfBar) == ["Am", "G", "Am", "G", "Am", "G", "Am", "G"])
        #expect(ChordDetector(changeRate: .perBar).detect(two, grid: grid).allSatisfy { $0.beats.lowerBound.isMultiple(of: 4) })
    }

    @Test func noChordForSilenceOrSingleNotes() {
        #expect(names([]).isEmpty)
        #expect(names(bar([64], 0)).isEmpty)
    }

    @Test func worksWhenMusicStartsBeforeTheGridOrigin() {
        let shifted = BeatGrid(bpm: 120, offset: 4)
        #expect(ChordDetector().detect(bar(openAm, 0) + bar(openC, 1), grid: shifted).map(\.beats) == [-8 ..< -4, -4..<0])
    }
}

@Suite struct VoicingTests {
    private func first(_ chord: Chord, _ instrument: Instrument = Instrument()) -> String? {
        VoicingLibrary(instrument: instrument).voicing(for: chord, notes: [])?.description
    }

    @Test func commonShapes() {
        #expect(first(Chord(root: 9, quality: .minor)) == "x02210")
        #expect(first(Chord(root: 0, quality: .major)) == "x32010")
        #expect(first(Chord(root: 7, quality: .major)) == "320003")
        #expect(first(Chord(root: 5, quality: .major)) == "133211")
        #expect(first(Chord(root: 11, quality: .minor)) == "x24432")
        #expect(first(Chord(root: 6, quality: .minor)) == "244222")
    }

    /// Every shape in the library must contain exactly the chord's notes, with the root in the bass.
    @Test(arguments: ChordQuality.allCases, [Instrument(), Instrument(capo: 3), Instrument(tuning: .halfStepDown), Instrument(tuning: .dropD), Instrument(tuning: .dadgad), Instrument(tuning: .openG)])
    func shapesSpellTheirChord(quality: ChordQuality, instrument: Instrument) {
        for root in 0..<12 {
            let chord = Chord(root: root, quality: quality)
            for voicing in VoicingLibrary(instrument: instrument).voicings(for: chord) {
                let pitches = voicing.positions.map(instrument.pitch(at:))
                let expected = Set(chord.pitchClasses)
                let heard = Set(pitches.map { $0 % 12 })
                #expect(heard.isSubset(of: expected), "\(chord) \(voicing)")
                #expect(expected.subtracting(heard).isSubset(of: [(root + 7) % 12]), "\(chord) \(voicing)")
                #expect(pitches.min()! % 12 == root, "\(chord) \(voicing)")
            }
        }
    }

    @Test func picksTheShapeBeingPlayed() {
        let library = VoicingLibrary(instrument: Instrument())
        let am = Chord(root: 9, quality: .minor)
        // Fifth-position Am barre: 577555.
        #expect(library.voicing(for: am, notes: strum([45, 52, 57, 60, 64, 69], beat: 0))?.description == "577555")
        #expect(library.voicing(for: am, notes: [], preferredFret: 5)?.description == "577555")
    }

    @Test func dropDUsesTheLowString() {
        #expect(first(Chord(root: 2, quality: .major), Instrument(tuning: .dropD)) == "000232")
    }

    @Test func bassHasNoShapes() {
        #expect(first(Chord(root: 9, quality: .minor), Instrument(tuning: .bass)) == nil)
    }

    @Test func highFretsAreSeparated() {
        #expect(ChordVoicing(frets: [10, 10, 12, 12, 12, nil]).description == "x-12-12-12-10-10")
    }
}

@Suite struct ChordAnnotationTests {
    private func arrange(_ notes: [NoteEvent], _ change: (inout ArrangementSettings) -> Void = { _ in }) -> Tablature {
        var settings = ArrangementSettings()
        settings.bpm = 120
        settings.chords.isEnabled = true
        change(&settings)
        return TabArranger.arrange(notes, settings: settings)
    }

    @Test func offByDefaultAndLeavesTheTabAlone() {
        let notes = bar(openAm, 0)
        var off = ArrangementSettings()
        off.bpm = 120
        #expect(TabArranger.arrange(notes, settings: off).chords.isEmpty)
        #expect(arrange(notes).chords.map { "\($0.name) \($0.voicing!)" } == ["Am x02210"])
    }

    @Test func namesAreRelativeToTheCapo() {
        // Am shape with capo 2 sounds as Bm.
        let tab = arrange(bar(openAm.map { $0 + 2 }, 0)) { $0.instrument.capo = 2 }
        #expect(tab.chords.map(\.name) == ["Am"])
        #expect(tab.chords.first?.chord.name == "Bm")
        #expect(tab.chords.first?.voicing?.description == "x02210")
    }

    /// A tab column: (string 1...6, fret).
    private func event(_ i: Int, _ positions: [(Int, Int)]) -> TabEvent {
        TabEvent(time: Double(i) * 0.25, gridIndex: i, notes: positions.map { string, fret in
            let position = TabPosition(string: string - 1, fret: fret)
            return TabNote(note: NoteEvent(start: Double(i) * 0.25, end: Double(i) * 0.25 + 0.2, pitch: Instrument().pitch(at: position)), position: position)
        })
    }

    /// G over an open D that the thumb keeps playing.
    @Test func namesTheOpenStringPedal() {
        let events = [event(0, [(4, 0), (2, 3)]), event(2, [(3, 0)]), event(4, [(1, 3)]), event(6, [(3, 0)]), event(8, [(4, 0), (2, 3)])]
        let span = ChordSpan(start: 0, end: 4, gridIndex: 0, chord: Chord(root: 7, quality: .major), voicing: nil)
        let shown = PlayedShapes(instrument: Instrument(), grid: grid).apply(to: [span], events: events)
        #expect(shown.map(\.name) == ["G/D"])
    }

    /// Open D with B3, then G5 B6 e5: the Dm7 is held as xx0565, not as the open xx0211.
    @Test func showsTheShapeTheTabPlays() {
        let grip = [(1, 5), (2, 6), (3, 5)], thumb = [(2, 3), (4, 0)]
        let events = [event(2, thumb), event(5, grip), event(7, thumb), event(9, grip), event(11, [(4, 0)]), event(14, grip)]
        let open = ChordVoicing(frets: [1, 1, 2, 0, nil, nil])
        let span = ChordSpan(start: 0, end: 2, gridIndex: 0, chord: Chord(root: 2, quality: .minor7), voicing: open)
        let shown = PlayedShapes(instrument: Instrument(), grid: grid).apply(to: [span], events: events)
        #expect(shown.map { "\($0.name) \($0.voicing!)" } == ["Dm7 xx0565"])
    }

    @Test func singleNotesGetOnlyAName() {
        let span = ChordSpan(start: 0, end: 2, gridIndex: 0, chord: Chord(root: 2, quality: .minor7))
        let shown = PlayedShapes(instrument: Instrument(), grid: grid).apply(to: [span], events: [event(0, [(1, 5)]), event(4, [(1, 13)])])
        #expect(shown.map(\.name) == ["Dm7"])
        #expect(shown[0].voicing == nil)
    }

    @Test func everyShapeIsOnTheStaff() {
        let tab = arrange(bar([41, 51, 56, 60], 0) + bar([46, 50, 56, 60, 65], 1) + bar(openC, 2))
        for chord in tab.chords {
            let under = Set(tab.events.filter { $0.time >= chord.start - 0.01 && $0.time < chord.end - 0.01 }.flatMap(\.notes).map(\.position))
            #expect(Set(chord.voicing!.positions).isSubset(of: under), "\(chord.name) \(chord.voicing!)")
        }
    }

    @Test func alterationsAreNamed() {
        let shapes = PlayedShapes(instrument: Instrument(), grid: grid)
        func name(_ chord: Chord, _ frets: [Int?]) -> String { shapes.name(of: chord, shape: ChordVoicing(frets: frets.reversed())) }
        #expect(name(Chord(root: 0, quality: .major), [nil, 3, 2, 0, 3, 0]) == "Cadd9")
        #expect(name(Chord(root: 9, quality: .minor), [5, nil, 5, 5, 5, nil]) == "Am7")
        #expect(name(Chord(root: 9, quality: .minor7), [5, nil, 5, 5, 5, 7]) == "Am9")
        #expect(name(Chord(root: 9, quality: .minor), [nil, 0, 2, 2, 1, 0]) == "Am")
        #expect(name(Chord(root: 2, quality: .major), [2, nil, 0, 2, 3, 2]) == "D/F#")
        #expect(name(Chord(root: 0, quality: .halfDiminished), [nil, 3, 4, 3, 4, nil]) == "Cm7b5")
        // x00232 has no B, so it can't be Bm7.
        #expect(shapes.chord(for: ChordVoicing(frets: [2, 3, 2, 0, 0, nil]), detected: Chord(root: 11, quality: .minor7)) == Chord(root: 2, quality: .major))
    }

    /// Two grips under one chord aren't merged into a shape nobody holds.
    @Test func gripsAreNotMixed() {
        let a7 = [event(0, [(5, 0), (4, 2), (3, 2), (2, 2)]), event(1, [(1, 0), (2, 2)]), event(2, [(6, 3), (4, 5), (3, 2)])]
        #expect(PlayedShapes(instrument: Instrument(), grid: grid).playedShape(for: Chord(root: 9, quality: .dominant7), events: a7)?.description == "x02220")
    }

    /// The same chord held at the nut and then up the neck gets a label for each position.
    @Test func labelsAMoveUpTheNeck() {
        let tab = arrange(bar(openAm, 0) + bar([57, 64, 69, 72, 76], 1))
        #expect(tab.chords.count == 2)
        #expect(tab.chords.first?.voicing?.description == "x02210")
        #expect((tab.chords.last?.voicing?.lowestFret ?? 0) >= 4)
    }

    @Test func tabUsesTheHeldShape() {
        // Fifth-position barre, picked one note at a time; without chords the tab drifts to open strings.
        let notes = arpeggio([45, 52, 57, 60, 64, 69], bar: 0)
        let tab = arrange(notes)
        let shape = Set(tab.chords[0].voicing!.positions)
        #expect(tab.chords[0].voicing?.description == "577555")
        #expect(tab.allNotes.allSatisfy { shape.contains($0.position) })
    }
}
