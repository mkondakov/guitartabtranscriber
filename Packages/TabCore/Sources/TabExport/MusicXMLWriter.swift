import Foundation
import TabCore

/// Writes a MusicXML 4.0 partwise score with a single TAB staff (string + fret per note),
/// importable by MuseScore, Guitar Pro and others.
///
/// Simplifications: one voice; each event lasts until the next event or the end of its
/// quantized length (whichever is sooner), never crossing a bar line; durations that are not
/// a plain/dotted value are split into tied notes.
public struct MusicXMLWriter: Sendable {
    public init() {}

    public func document(for tab: Tablature, title: String = "Transcription") -> String {
        let grid = tab.grid
        let spm = grid.stepsPerMeasure
        let divisions = grid.stepsPerBeat // divisions per quarter note == steps per beat
        let tuning = tab.instrument.tuning

        var xml = """
        <?xml version="1.0" encoding="UTF-8" standalone="no"?>
        <!DOCTYPE score-partwise PUBLIC "-//Recordare//DTD MusicXML 4.0 Partwise//EN" "http://www.musicxml.org/dtds/partwise.dtd">
        <score-partwise version="4.0">
          <work><work-title>\(Self.escape(title))</work-title></work>
          <part-list><score-part id="P1"><part-name>Guitar</part-name></score-part></part-list>
          <part id="P1">

        """

        func floorDiv(_ a: Int, _ b: Int) -> Int { a >= 0 ? a / b : -((-a + b - 1) / b) }
        let events = tab.events.sorted { $0.gridIndex < $1.gridIndex }
        let firstMeasure = events.first.map { floorDiv($0.gridIndex, spm) } ?? 0
        let lastMeasure = events.last.map { floorDiv($0.gridIndex, spm) } ?? 0

        for (measureNumber, m) in (firstMeasure...lastMeasure).enumerated() {
            xml += "    <measure number=\"\(measureNumber + 1)\">\n"
            if measureNumber == 0 {
                xml += "      <attributes>\n"
                xml += "        <divisions>\(divisions)</divisions>\n"
                xml += "        <key><fifths>0</fifths></key>\n"
                xml += "        <time><beats>\(grid.beatsPerMeasure)</beats><beat-type>4</beat-type></time>\n"
                xml += "        <clef><sign>TAB</sign><line>5</line></clef>\n"
                xml += "        <staff-details>\n          <staff-lines>\(tuning.stringCount)</staff-lines>\n"
                for (line, midi) in tuning.strings.reversed().enumerated() {
                    let (step, alter, octave) = Self.spell(midi)
                    xml += "          <staff-tuning line=\"\(line + 1)\"><tuning-step>\(step)</tuning-step>"
                    if alter != 0 { xml += "<tuning-alter>\(alter)</tuning-alter>" }
                    xml += "<tuning-octave>\(octave)</tuning-octave></staff-tuning>\n"
                }
                if tab.instrument.capo > 0 { xml += "          <capo>\(tab.instrument.capo)</capo>\n" }
                xml += "        </staff-details>\n      </attributes>\n"
                xml += "      <direction placement=\"above\"><direction-type><metronome><beat-unit>quarter</beat-unit><per-minute>\(Int(grid.bpm.rounded()))</per-minute></metronome></direction-type><sound tempo=\"\(Int(grid.bpm.rounded()))\"/></direction>\n"
            }

            let start = m * spm
            let end = start + spm
            let inMeasure = events.filter { $0.gridIndex >= start && $0.gridIndex < end }
            var cursor = start
            // Chord symbols due before `limit`, placed relative to the current position.
            var pending = tab.chords.filter { $0.gridIndex >= start && $0.gridIndex < end }[...]
            func harmonies(before limit: Int) -> String {
                var out = ""
                while let span = pending.first, span.gridIndex < limit {
                    out += harmony(span, offset: span.gridIndex - cursor)
                    pending.removeFirst()
                }
                return out
            }
            for (i, event) in inMeasure.enumerated() {
                if event.gridIndex > cursor {
                    xml += harmonies(before: event.gridIndex)
                    xml += rests(event.gridIndex - cursor, divisions: divisions)
                    cursor = event.gridIndex
                }
                let nextStart = i + 1 < inMeasure.count ? inMeasure[i + 1].gridIndex : end
                let ownLength = event.notes.map { grid.quantizedSteps(forDuration: $0.note.duration) }.max() ?? 1
                let length = max(1, min(nextStart - event.gridIndex, ownLength))
                xml += harmonies(before: event.gridIndex + length)
                xml += chord(event, steps: length, divisions: divisions)
                cursor = event.gridIndex + length
            }
            xml += harmonies(before: end)
            if cursor < end { xml += rests(end - cursor, divisions: divisions) }
            xml += "    </measure>\n"
        }
        xml += "  </part>\n</score-partwise>\n"
        return xml
    }

    // MARK: - Pieces

    /// A chord symbol (as it sounds, like the notes) with its fretboard diagram.
    private func harmony(_ span: ChordSpan, offset: Int) -> String {
        let (step, alter) = span.chord.rootSpelling
        var out = "      <harmony placement=\"above\">\n        <root><root-step>\(step)</root-step>"
        if alter != 0 { out += "<root-alter>\(alter)</root-alter>" }
        out += "</root>\n        <kind text=\"\(span.chord.quality.suffix)\">\(Self.kind(span.chord.quality))</kind>\n"
        if let voicing = span.voicing {
            let frets = voicing.frets.compactMap { $0 }
            let first = (frets.max() ?? 0) <= 4 ? 1 : max(1, voicing.lowestFret)
            out += "        <frame><frame-strings>\(voicing.frets.count)</frame-strings><frame-frets>\(max(4, (frets.max() ?? 0) - first + 1))</frame-frets>"
            if first > 1 { out += "<first-fret>\(first)</first-fret>" }
            for position in voicing.positions.reversed() {
                out += "<frame-note><string>\(position.string + 1)</string><fret>\(position.fret)</fret></frame-note>"
            }
            out += "</frame>\n"
        }
        if offset != 0 { out += "        <offset>\(offset)</offset>\n" }
        return out + "      </harmony>\n"
    }

    static func kind(_ quality: ChordQuality) -> String {
        switch quality {
        case .major: "major"
        case .minor: "minor"
        case .dominant7: "dominant"
        case .major7: "major-seventh"
        case .minor7: "minor-seventh"
        case .sus2: "suspended-second"
        case .sus4: "suspended-fourth"
        case .power: "power"
        case .diminished: "diminished"
        case .halfDiminished: "half-diminished"
        case .augmented: "augmented"
        }
    }

    private func chord(_ event: TabEvent, steps: Int, divisions: Int) -> String {
        let pieces = Self.split(steps, divisions: divisions)
        var out = ""
        let notes = event.notes.sorted { $0.note.pitch < $1.note.pitch }
        for (p, piece) in pieces.enumerated() {
            for (n, tabNote) in notes.enumerated() {
                let (step, alter, octave) = Self.spell(tabNote.note.pitch)
                out += "      <note>\n"
                if n > 0 { out += "        <chord/>\n" }
                out += "        <pitch><step>\(step)</step>"
                if alter != 0 { out += "<alter>\(alter)</alter>" }
                out += "<octave>\(octave)</octave></pitch>\n"
                out += "        <duration>\(piece.duration)</duration>\n"
                if p > 0 { out += "        <tie type=\"stop\"/>\n" }
                if p < pieces.count - 1 { out += "        <tie type=\"start\"/>\n" }
                out += "        <type>\(piece.type)</type>\n"
                if piece.dotted { out += "        <dot/>\n" }
                out += "        <notations>\n"
                if p > 0 { out += "          <tied type=\"stop\"/>\n" }
                if p < pieces.count - 1 { out += "          <tied type=\"start\"/>\n" }
                out += "          <technical><string>\(tabNote.position.string + 1)</string><fret>\(tabNote.position.fret)</fret></technical>\n"
                out += "        </notations>\n      </note>\n"
            }
        }
        return out
    }

    private func rests(_ steps: Int, divisions: Int) -> String {
        Self.split(steps, divisions: divisions).map { piece in
            "      <note><rest/><duration>\(piece.duration)</duration><type>\(piece.type)</type>\(piece.dotted ? "<dot/>" : "")</note>\n"
        }.joined()
    }

    struct Piece: Equatable { var duration: Int; var type: String; var dotted: Bool }

    /// Splits a length in divisions into plain or dotted note values (largest first).
    static func split(_ length: Int, divisions: Int) -> [Piece] {
        // Note values expressed as fractions of a quarter: whole=4 … 64th=1/16.
        let values: [(String, Double)] = [("whole", 4), ("half", 2), ("quarter", 1), ("eighth", 0.5), ("16th", 0.25), ("32nd", 0.125), ("64th", 0.0625)]
        var options: [Piece] = []
        for (name, quarters) in values {
            let plain = quarters * Double(divisions)
            let dotted = plain * 1.5
            if dotted == dotted.rounded() && dotted >= 1 { options.append(Piece(duration: Int(dotted), type: name, dotted: true)) }
            if plain == plain.rounded() && plain >= 1 { options.append(Piece(duration: Int(plain), type: name, dotted: false)) }
        }
        options.sort { $0.duration > $1.duration }
        var remaining = length
        var result: [Piece] = []
        while remaining > 0 {
            guard let piece = options.first(where: { $0.duration <= remaining }) else { break }
            result.append(piece)
            remaining -= piece.duration
        }
        return result
    }

    static func spell(_ midi: Int) -> (step: String, alter: Int, octave: Int) {
        let names: [(String, Int)] = [("C", 0), ("C", 1), ("D", 0), ("D", 1), ("E", 0), ("F", 0), ("F", 1), ("G", 0), ("G", 1), ("A", 0), ("A", 1), ("B", 0)]
        let pc = ((midi % 12) + 12) % 12
        return (names[pc].0, names[pc].1, midi / 12 - 1)
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }
}
