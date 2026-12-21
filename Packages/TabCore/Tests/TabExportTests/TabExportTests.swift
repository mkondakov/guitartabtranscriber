import Foundation
import Testing
import TabCore
@testable import TabExport

private func makeTab() -> Tablature {
    let grid = BeatGrid(bpm: 120, offset: 0, stepsPerBeat: 4, beatsPerMeasure: 4)
    func note(_ step: Int, _ string: Int, _ fret: Int, len: Int = 2) -> TabNote {
        let pitch = Instrument().pitch(at: TabPosition(string: string, fret: fret))
        let start = grid.time(forGridIndex: step)
        return TabNote(note: NoteEvent(start: start, end: start + Double(len) * grid.stepDuration, pitch: pitch, amplitude: 0.5),
                       position: TabPosition(string: string, fret: fret))
    }
    let events = [
        TabEvent(time: 0, gridIndex: 0, notes: [note(0, 5, 0), note(0, 4, 2)]),
        TabEvent(time: grid.time(forGridIndex: 4), gridIndex: 4, notes: [note(4, 0, 12)]),
        TabEvent(time: grid.time(forGridIndex: 17), gridIndex: 17, notes: [note(17, 2, 5, len: 4)]),
    ]
    return Tablature(instrument: Instrument(), grid: grid, events: events)
}

@Suite struct ASCIITabTests {
    @Test func rendersStringsMeasuresAndFrets() {
        let text = ASCIITabRenderer(measuresPerLine: 4, includeHeader: false).render(makeTab())
        let lines = text.split(separator: "\n").map(String.init)
        #expect(lines.count == 6)
        #expect(lines.map { String($0.prefix(2)) } == ["e|", "B|", "G|", "D|", "A|", "E|"])
        // All string lines have equal length and two measures (three bar lines).
        #expect(Set(lines.map(\.count)).count == 1)
        #expect(lines[0].filter { $0 == "|" }.count == 3)
        // Chord at step 0 on A (2) and E (0), aligned in the same column.
        #expect(lines[5].hasPrefix("E|0"))
        #expect(lines[4].hasPrefix("A|2"))
        // Two-digit fret widens its column for every string.
        let col = lines[0].range(of: "12")!.lowerBound
        let offset = lines[0].distance(from: lines[0].startIndex, to: col)
        #expect(Array(lines[1])[offset] == "-" && Array(lines[1])[offset + 1] == "-")
        // Note in second measure, step 1 of it.
        #expect(lines[2].contains("|--5"))
    }

    @Test func wrapsLines() {
        var tab = makeTab()
        tab.events.append(TabEvent(time: 10, gridIndex: 16 * 5, notes: [tab.events[0].notes[0]]))
        let text = ASCIITabRenderer(measuresPerLine: 2, includeHeader: false).render(tab)
        let blocks = text.components(separatedBy: "\n\n").filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        #expect(blocks.count == 3) // measures 0-1, 2-3, 4-5
    }

    @Test func headerMentionsTuningTempoAndCapo() {
        var tab = makeTab()
        tab.instrument.capo = 3
        let text = ASCIITabRenderer().render(tab, title: "Song")
        #expect(text.hasPrefix("Song\n"))
        #expect(text.contains("Standard"))
        #expect(text.contains("Capo 3"))
        #expect(text.contains("120 BPM"))
        #expect(text.contains("\n0:00\n")) // time of the first line
    }

    @Test func emptyTab() {
        let tab = Tablature(instrument: Instrument(), grid: BeatGrid(bpm: 90), events: [])
        #expect(ASCIITabRenderer().render(tab).contains("(no notes)"))
    }
}

/// Minimal SMF reader used to verify the writer.
private struct ParsedMIDI {
    var format = 0, tracks = 0, division = 0
    var tempoMPQ: Int?
    var program: Int?
    var notes: [(tick: Int, pitch: Int, on: Bool, velocity: Int)] = []

    init(_ data: Data) throws {
        let b = [UInt8](data)
        func u16(_ i: Int) -> Int { Int(b[i]) << 8 | Int(b[i + 1]) }
        func u32(_ i: Int) -> Int { Int(b[i]) << 24 | Int(b[i + 1]) << 16 | Int(b[i + 2]) << 8 | Int(b[i + 3]) }
        guard String(bytes: b[0..<4], encoding: .ascii) == "MThd" else { throw CocoaError(.fileReadCorruptFile) }
        format = u16(8); tracks = u16(10); division = u16(12)
        guard String(bytes: b[14..<18], encoding: .ascii) == "MTrk" else { throw CocoaError(.fileReadCorruptFile) }
        let end = 22 + u32(18)
        guard end == b.count else { throw CocoaError(.fileReadCorruptFile) }
        var i = 22, tick = 0
        while i < end {
            var delta = 0
            repeat { delta = delta << 7 | Int(b[i] & 0x7F); i += 1 } while b[i - 1] & 0x80 != 0
            tick += delta
            let status = b[i]
            switch status & 0xF0 {
            case 0x90: notes.append((tick, Int(b[i + 1]), b[i + 2] > 0, Int(b[i + 2]))); i += 3
            case 0x80: notes.append((tick, Int(b[i + 1]), false, 0)); i += 3
            case 0xC0: program = Int(b[i + 1]); i += 2
            case 0xF0:
                let type = b[i + 1], len = Int(b[i + 2])
                if type == 0x51 { tempoMPQ = Int(b[i + 3]) << 16 | Int(b[i + 4]) << 8 | Int(b[i + 5]) }
                i += 3 + len
            default: throw CocoaError(.fileReadCorruptFile)
            }
        }
    }
}

@Suite struct MIDIWriterTests {
    @Test func writesValidSingleTrackFile() throws {
        let grid = BeatGrid(bpm: 100, offset: 0.5)
        let notes = [
            NoteEvent(start: 0.5, end: 1.1, pitch: 40, amplitude: 1),
            NoteEvent(start: 1.1, end: 1.4, pitch: 64, amplitude: 0.5),
        ]
        let midi = try ParsedMIDI(MIDIFileWriter(ticksPerQuarter: 480).data(notes: notes, grid: grid))
        #expect(midi.format == 0 && midi.tracks == 1 && midi.division == 480)
        #expect(midi.tempoMPQ == 600_000)
        #expect(midi.program == 25)
        let ons = midi.notes.filter(\.on)
        #expect(ons.map(\.pitch) == [40, 64])
        #expect(ons[0].tick == 0) // offset shifts time zero
        #expect(ons[1].tick == 480) // 0.6 s at 100 BPM = one quarter
        #expect(ons[0].velocity == 127)
        #expect(ons[1].velocity == 64)
        // Note-off of the first note precedes note-on of the second at the same tick.
        let order = midi.notes.map { "\($0.on ? "on" : "off")\($0.pitch)@\($0.tick)" }
        #expect(order.firstIndex(of: "off40@480")! < order.firstIndex(of: "on64@480")!)
    }

    @Test func followsAVaryingTempo() throws {
        // The second beat lasts a full second, the others half of one.
        let grid = BeatGrid(bpm: 120, beatTimes: [0, 0.5, 1.5, 2])
        let notes = [0, 0.5, 1.5].map { NoteEvent(start: $0, end: $0 + 0.4, pitch: 60) }
        let data = MIDIFileWriter().data(notes: notes, grid: grid)
        let midi = try ParsedMIDI(data)
        #expect(midi.notes.filter(\.on).map(\.tick) == [0, 480, 960]) // on the beats in the score
        // One tempo event per beat: 500000, 1000000, 500000, 500000 microseconds.
        let bytes = [UInt8](data)
        let tempi = bytes.indices.dropLast(5).filter { bytes[$0] == 0xFF && bytes[$0 + 1] == 0x51 && bytes[$0 + 2] == 3 }
            .map { Int(bytes[$0 + 3]) << 16 | Int(bytes[$0 + 4]) << 8 | Int(bytes[$0 + 5]) }
        #expect(tempi == [500_000, 1_000_000, 500_000, 500_000])
    }

    @Test func quantizationSnapsToGrid() throws {
        let grid = BeatGrid(bpm: 120, offset: 0) // 16th = 0.125 s = 120 ticks
        let notes = [NoteEvent(start: 0.13, end: 0.36, pitch: 60)]
        let midi = try ParsedMIDI(MIDIFileWriter().data(notes: notes, grid: grid, quantize: true))
        #expect(midi.notes.map(\.tick) == [120, 360])
    }

    @Test func variableLengthEncoding() {
        #expect(MIDIFileWriter.variableLength(0) == [0x00])
        #expect(MIDIFileWriter.variableLength(0x7F) == [0x7F])
        #expect(MIDIFileWriter.variableLength(0x80) == [0x81, 0x00])
        #expect(MIDIFileWriter.variableLength(0x0FFFFFFF) == [0xFF, 0xFF, 0xFF, 0x7F])
    }
}

@Suite struct MusicXMLTests {
    @Test func producesWellFormedTabScore() throws {
        let xml = MusicXMLWriter().document(for: makeTab(), title: "A & B")
        let doc = try XMLDocument(xmlString: xml, options: [])
        #expect(try doc.nodes(forXPath: "//measure").count == 2)
        #expect(try doc.nodes(forXPath: "//staff-tuning").count == 6)
        #expect(try doc.nodes(forXPath: "//clef/sign").first?.stringValue == "TAB")
        #expect(try doc.nodes(forXPath: "//work-title").first?.stringValue == "A & B")
        let frets = try doc.nodes(forXPath: "//technical/fret").compactMap(\.stringValue)
        #expect(frets == ["0", "2", "12", "5"])
        let strings = try doc.nodes(forXPath: "//technical/string").compactMap(\.stringValue)
        #expect(strings == ["6", "5", "1", "3"])
        // Every measure's durations add up to a full 4/4 bar (16 sixteenths with divisions=4).
        for measure in try doc.nodes(forXPath: "//measure") {
            let durations = try measure.nodes(forXPath: "note[not(chord)]/duration").compactMap { Int($0.stringValue ?? "") }
            #expect(durations.reduce(0, +) == 16)
        }
    }

    @Test func splitsDurationsIntoNoteValues() {
        let pieces = MusicXMLWriter.split(7, divisions: 4).map { "\($0.type)\($0.dotted ? "." : "")" }
        #expect(pieces == ["quarter.", "16th"]) // 6 + 1
        #expect(MusicXMLWriter.split(16, divisions: 4).map(\.type) == ["whole"])
        #expect(MusicXMLWriter.split(5, divisions: 4).map(\.duration) == [4, 1])
    }

    @Test func spellsPitches() {
        #expect(MusicXMLWriter.spell(61) == ("C", 1, 4))
        #expect(MusicXMLWriter.spell(40) == ("E", 0, 2))
    }
}

@Suite struct ChordExportTests {
    private let tab: Tablature = {
        let grid = BeatGrid(bpm: 120)
        let voicing = ChordVoicing(frets: [0, 1, 2, 2, 0, nil])
        let notes = [0.0, 1.0].map { t in
            TabEvent(time: t, gridIndex: grid.gridIndex(for: t), notes: [TabNote(note: NoteEvent(start: t, end: t + 0.5, pitch: 45), position: TabPosition(string: 4, fret: 0))])
        }
        return Tablature(instrument: Instrument(), grid: grid, events: notes, chords: [
            ChordSpan(start: 0, end: 1, gridIndex: 0, chord: Chord(root: 9, quality: .minor), voicing: voicing),
            ChordSpan(start: 1.5, end: 2, gridIndex: 12, chord: Chord(root: 10, quality: .major), voicing: nil),
        ])
    }()

    @Test func asciiPutsNameAndShapeAboveTheBeat() {
        let lines = ASCIITabRenderer(includeHeader: false).render(tab).components(separatedBy: "\n")
        #expect(lines[0] == "    Am                    Bb")
        #expect(lines[1] == "  x02210")
        #expect(lines[2].hasPrefix("e|") || lines[2].hasPrefix("E|"))
        #expect(lines.count == 10)
    }

    @Test func asciiMakesRoomForCloseChords() {
        var close = tab
        close.chords[1].gridIndex = 1
        let lines = ASCIITabRenderer(includeHeader: false).render(close).components(separatedBy: "\n")
        #expect(lines[0] == "    Am   Bb")
        #expect(Set(lines[2..<8].map(\.count)).count == 1)
    }

    @Test func midiHasMarkers() {
        let bytes = [UInt8](MIDIFileWriter().data(for: tab))
        let marker: [UInt8] = [0xFF, 0x06, 2] + Array("Am".utf8)
        #expect(bytes.indices.contains { Array(bytes[$0...].prefix(marker.count)) == marker })
    }

    @Test func musicXMLHasChordSymbols() throws {
        let xml = MusicXMLWriter().document(for: tab)
        #expect(xml.contains("<root-step>A</root-step></root>\n        <kind text=\"m\">minor</kind>"))
        #expect(xml.contains("<frame-note><string>5</string><fret>0</fret></frame-note><frame-note><string>4</string><fret>2</fret></frame-note>"))
        #expect(xml.contains("<root-step>B</root-step><root-alter>-1</root-alter>"))
        #expect(throws: Never.self) { try XMLDocument(xmlString: xml, options: .nodeLoadExternalEntitiesNever) }
    }
}
