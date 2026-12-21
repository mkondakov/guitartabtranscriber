import Foundation
import TabCore

/// Writes a Standard MIDI File (format 0, single track) from note events.
public struct MIDIFileWriter: Sendable {
    public var ticksPerQuarter: Int
    /// General MIDI program (0-based). 25 = Acoustic Guitar (steel).
    public var program: Int

    public init(ticksPerQuarter: Int = 480, program: Int = 25) {
        self.ticksPerQuarter = ticksPerQuarter
        self.program = program
    }

    /// - Parameters:
    ///   - grid: tempo/time signature; times are written relative to `grid.offset`.
    ///   - quantize: snap note starts and lengths to the grid.
    ///   - chords: written as marker events with the sounding chord name.
    public func data(notes: [NoteEvent], grid: BeatGrid, quantize: Bool = false, chords: [ChordSpan] = []) -> Data {
        func tempoEvent(_ beatDuration: TimeInterval) -> [UInt8] {
            let mpq = Int((beatDuration * 1_000_000).rounded())
            return [0xFF, 0x51, 0x03, UInt8((mpq >> 16) & 0xFF), UInt8((mpq >> 8) & 0xFF), UInt8(mpq & 0xFF)]
        }
        func ticks(_ seconds: TimeInterval) -> Int { max(0, Int((grid.beat(at: seconds) * Double(ticksPerQuarter)).rounded())) }

        struct Message { var tick: Int; var order: Int; var bytes: [UInt8] }
        var messages: [Message] = []
        for note in notes {
            var start = note.start, end = note.end
            if quantize {
                let steps = grid.quantizedSteps(forDuration: note.duration)
                start = grid.quantize(note.start)
                end = grid.time(forGridIndex: grid.gridIndex(for: note.start) + steps)
            }
            let on = ticks(start)
            let off = max(on + 1, ticks(end))
            let pitch = UInt8(clamping: max(0, min(127, note.pitch)))
            messages.append(Message(tick: on, order: 1, bytes: [0x90, pitch, UInt8(note.velocity)]))
            messages.append(Message(tick: off, order: 0, bytes: [0x80, pitch, 0]))
        }
        for span in chords {
            let time = quantize ? grid.time(forGridIndex: span.gridIndex) : span.start
            let text = Array(span.chord.name.utf8)
            messages.append(Message(tick: ticks(time), order: -1, bytes: [0xFF, 0x06] + Self.variableLength(text.count) + text))
        }
        // A tempo change on every beat keeps the file in time with the recording.
        for i in grid.beatTimes.indices.dropFirst() {
            let length = i + 1 < grid.beatTimes.count ? grid.beatTimes[i + 1] - grid.beatTimes[i] : grid.beatDuration
            messages.append(Message(tick: i * ticksPerQuarter, order: -2, bytes: tempoEvent(length)))
        }
        // Note-offs before note-ons at the same tick so repeated notes retrigger.
        messages.sort { ($0.tick, $0.order) < ($1.tick, $1.order) }

        var track: [UInt8] = []
        // Tempo (microseconds per quarter).
        let beats = grid.beatTimes
        track += [0x00] + tempoEvent(beats.count > 1 ? beats[1] - beats[0] : grid.beatDuration)
        // Time signature n/4, 24 clocks per click, 8 32nds per quarter.
        track += [0x00, 0xFF, 0x58, 0x04, UInt8(grid.beatsPerMeasure), 0x02, 24, 8]
        // Program change.
        track += [0x00, 0xC0, UInt8(clamping: program)]

        var lastTick = 0
        for message in messages {
            track += Self.variableLength(message.tick - lastTick)
            track += message.bytes
            lastTick = message.tick
        }
        track += [0x00, 0xFF, 0x2F, 0x00] // end of track

        var data: [UInt8] = Array("MThd".utf8) + Self.be32(6) + Self.be16(0) + Self.be16(1) + Self.be16(ticksPerQuarter)
        data += Array("MTrk".utf8) + Self.be32(track.count) + track
        return Data(data)
    }

    public func data(for tab: Tablature, quantize: Bool = true) -> Data {
        data(notes: tab.allNotes.map(\.note), grid: tab.grid, quantize: quantize, chords: tab.chords)
    }

    static func variableLength(_ value: Int) -> [UInt8] {
        var v = max(0, value)
        var bytes = [UInt8(v & 0x7F)]
        v >>= 7
        while v > 0 {
            bytes.insert(UInt8(v & 0x7F) | 0x80, at: 0)
            v >>= 7
        }
        return bytes
    }

    static func be32(_ v: Int) -> [UInt8] { [UInt8((v >> 24) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)] }
    static func be16(_ v: Int) -> [UInt8] { [UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)] }
}
