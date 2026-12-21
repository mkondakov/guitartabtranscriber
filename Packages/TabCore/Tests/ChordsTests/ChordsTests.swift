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

    @Test func tabUsesTheHeldShape() {
        // Fifth-position barre, picked one note at a time; without chords the tab drifts to open strings.
        let notes = arpeggio([45, 52, 57, 60, 64, 69], bar: 0)
        let tab = arrange(notes)
        let shape = Set(tab.chords[0].voicing!.positions)
        #expect(tab.chords[0].voicing?.description == "577555")
        #expect(tab.allNotes.allSatisfy { shape.contains($0.position) })
    }
}
