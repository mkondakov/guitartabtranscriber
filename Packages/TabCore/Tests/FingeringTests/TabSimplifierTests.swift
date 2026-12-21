import Foundation
import TabCore
import Testing
@testable import Fingering

/// Notes given as (string 1...6 from the top line, fret), one inner array per eighth note.
private func notes(_ columns: [[(Int, Int)]], spacing: Double = 0.25) -> [NoteEvent] {
    columns.enumerated().flatMap { i, column in
        column.map { string, fret in
            NoteEvent(start: Double(i) * spacing, end: Double(i) * spacing + 0.96 * spacing, pitch: Tuning.standard.strings[string - 1] + fret)
        }
    }
}

private func arrange(_ notes: [NoteEvent], simplify: Bool = true, maxJump: Int = 8) -> Tablature {
    var settings = ArrangementSettings()
    settings.bpm = 120
    settings.simplification = SimplificationSettings(isEnabled: simplify, maxJump: maxJump)
    return TabArranger.arrange(notes, settings: settings)
}

@Suite struct TabSimplifierTests {
    private let gChord = [(2, 3), (3, 0), (4, 0), (6, 3)]

    /// 3x003x, a lone 17 on the high string, then open strings.
    @Test func dropsALoneFarNoteBetweenOpenChords() {
        let input = notes([gChord, [], [(1, 17)], [(1, 0), (3, 0)]])
        #expect(arrange(input, simplify: false).allNotes.contains { $0.position.fret == 17 })
        let tab = arrange(input)
        #expect(tab.simplifiedNotes.map(\.pitch) == [81])
        #expect(tab.allNotes.count == input.count - 1)
        #expect(tab.allNotes.allSatisfy { $0.position.fret <= 3 })
    }

    /// x-0-7-7-10 followed by a chord at the second fret: a real position change.
    @Test func keepsAChordUpTheNeck() {
        let input = notes([[(1, 10), (2, 7), (3, 7), (4, 0)], [(1, 3)], [(3, 2)], [(1, 2), (2, 3), (3, 2), (4, 0)], [(4, 0)], [(3, 0)], [(1, 0), (2, 2)]])
        let tab = arrange(input)
        #expect(tab.simplifiedNotes.isEmpty)
        #expect(tab.events == arrange(input, simplify: false).events)
    }

    /// The exact positions of a bar of G with a 17 on the A string under open strings; the single 10 stays.
    @Test func flagsAFarNoteInsideAnOpenChordButNotAReachableOne() {
        let columns: [[(Int, Int)]] = [
            [(2, 3), (4, 0)], [(2, 3), (3, 2), (4, 0)], [(1, 10)], [(4, 0)], [(2, 0), (3, 0), (4, 0), (5, 17)], [(2, 0), (3, 0), (6, 3)],
            [(2, 3), (4, 0)], [(2, 3), (3, 0), (4, 0), (6, 3)], [(4, 0), (5, 2)], [(1, 1), (2, 3), (3, 0), (4, 0), (6, 3)],
        ]
        #expect(TabSimplifier().outliers(in: events(columns)).map(\.pitch) == [62])
    }

    /// Stacked overtones between open strings look like a chord at fret 19, but only once.
    @Test func flagsAnExtremeOneOffStack() {
        let columns: [[(Int, Int)]] = [[(2, 3), (4, 0)], [(1, 0), (3, 19), (5, 21), (6, 22)], [(4, 0)], [(2, 3), (4, 0)]]
        #expect(TabSimplifier().outliers(in: events(columns)).count == 3)
    }

    /// Tab events with fixed positions, bypassing the fingering optimizer.
    private func events(_ columns: [[(Int, Int)]]) -> [TabEvent] {
        columns.enumerated().map { i, column in
            TabEvent(time: Double(i) * 0.25, gridIndex: i, notes: zip(column, notes([column])).map { position, note in
                var note = note
                note.start += Double(i) * 0.25
                note.end += Double(i) * 0.25
                return TabNote(note: note, position: TabPosition(string: position.0 - 1, fret: position.1))
            })
        }
    }

    /// A D chord, 10 and 8 a 16th later, and back a 16th after that. The 8 is a G that fits at the
    /// third fret; the 10 has no lower position.
    @Test func quickTripUpTheNeckIsPlayedInPlace() {
        let input = notes([[(1, 2), (2, 3), (3, 2), (4, 0)], [(1, 10), (2, 8)], [(3, 2)], [(1, 2), (2, 3)]], spacing: 0.2)
        let tab = arrange(input)
        #expect(tab.simplifiedNotes.map(\.pitch) == [74])
        #expect(tab.events[1].notes.map(\.position) == [TabPosition(string: 0, fret: 3)])
    }

    /// The same jump with time to move is a normal position change.
    @Test func slowTripUpTheNeckStays() {
        let input = notes([[(1, 2), (2, 3), (3, 2), (4, 0)], [(1, 10), (2, 8)], [(3, 2)], [(1, 2), (2, 3)]], spacing: 0.5)
        #expect(arrange(input).simplifiedNotes.isEmpty)
    }

    @Test func keepsALickUpTheNeck() {
        let input = notes([gChord, [], [(1, 15)], [(1, 17)], [(1, 19)], [(1, 17)], [], gChord, gChord])
        #expect(arrange(input).simplifiedNotes.isEmpty)
    }

    @Test func maxJumpControlsStrictness() {
        let input = notes([gChord, [], [(1, 10)], [], gChord])
        #expect(arrange(input, maxJump: 8).simplifiedNotes.isEmpty)
        #expect(arrange(input, maxJump: 5).simplifiedNotes.map(\.pitch) == [74])
    }

    @Test func twoNotesAloneLoseOnlyTheHighOne() {
        #expect(arrange(notes([[(5, 2)], [(1, 17)], [(1, 0)]])).simplifiedNotes.map(\.pitch) == [81])
    }

    @Test func offByDefault() {
        #expect(!ArrangementSettings().simplification.isEnabled)
        #expect(arrange(notes([gChord, [(1, 17)], gChord]), simplify: false).simplifiedNotes.isEmpty)
    }
}
