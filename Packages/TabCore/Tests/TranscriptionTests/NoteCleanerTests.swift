import Foundation
import Testing
import TabCore
@testable import Transcription

@Suite struct NoteCleanerTests {
    private let rate = 22_050.0

    /// Plucked strings: decaying tones with six partials.
    private func audio(_ plucks: [(time: Double, pitch: Int)], duration: Double = 4) -> [Float] {
        var out = [Float](repeating: 0, count: Int(duration * rate))
        for pluck in plucks {
            let frequency = PitchName.frequency(for: Double(pluck.pitch))
            let next = plucks.filter { $0.pitch == pluck.pitch && $0.time > pluck.time }.map(\.time).min() ?? duration
            for i in Int(pluck.time * rate)..<Int(next * rate) {
                let t = Double(i) / rate - pluck.time
                let tone = (1...6).reduce(0.0) { $0 + sin(2 * .pi * frequency * Double($1) * t) / Double($1) }
                out[i] += Float(0.15 * tone * exp(-1.2 * t) * min(1, t / 0.004))
            }
        }
        return out
    }

    private func note(_ start: Double, _ pitch: Int, amplitude: Float = 0.6, length: Double = 0.5) -> NoteEvent {
        NoteEvent(start: start, end: start + length, pitch: pitch, amplitude: amplitude)
    }

    private func clean(_ notes: [NoteEvent], _ plucks: [(time: Double, pitch: Int)]) -> [NoteEvent] {
        NoteCleaner().clean(notes, audio: audio(plucks), sampleRate: rate)
    }

    @Test func dropsRingingStringReportedAgain() {
        // The low string is plucked once; the tracker reports it again under each later note.
        let result = clean(
            [note(0.5, 45), note(1, 45), note(1, 59), note(1.5, 45), note(1.5, 62)],
            [(0.5, 45), (1, 59), (1.5, 62)])
        #expect(result.map(\.pitch) == [45, 59, 62])
        #expect(result.map(\.start) == [0.5, 1, 1.5])
        #expect(result[0].end == 2) // it rang on all the time
    }

    @Test func keepsStringPluckedAgainWhileRinging() {
        let plucks = [(0.5, 45), (1.0, 45), (1.5, 45)].map { (time: $0.0, pitch: $0.1) }
        #expect(clean(plucks.map { note($0.time, $0.pitch) }, plucks).count == 3)
    }

    @Test func keepsRepeatAfterTheStringStopped() {
        // No longer ringing when it is reported again, so there is nothing to check.
        let notes = [note(0.5, 45, length: 0.3), note(1.5, 45)]
        #expect(NoteCleaner().clean(notes, audio: [], sampleRate: rate) == notes)
    }

    @Test func dropsQuietOvertonesButKeepsLoudOctaves() {
        let quiet = clean([note(0.5, 45, amplitude: 0.7), note(0.5, 57, amplitude: 0.35), note(0.5, 64, amplitude: 0.3)], [(0.5, 45)])
        #expect(quiet.map(\.pitch) == [45])
        let octave = clean([note(0.5, 45, amplitude: 0.7), note(0.5, 57, amplitude: 0.65)], [(0.5, 45), (0.5, 57)])
        #expect(octave.map(\.pitch) == [45, 57])
    }

    @Test func dropsOvertoneOfStringThatStillRings() {
        let result = clean(
            [note(0.5, 45, amplitude: 0.7, length: 2), note(1, 59), note(1, 57, amplitude: 0.35)],
            [(0.5, 45), (1, 59)])
        #expect(result.map(\.pitch) == [45, 59])
    }

    @Test func keepsDoubledNotesOfStrummedChord() {
        // Open E minor: the upper E, B and E are overtones of the lower strings, but really played.
        let chord = [40, 47, 52, 55, 59, 64]
        let notes = chord.enumerated().map { note(0.5 + Double($0) * 0.006, $1, amplitude: $1 > 50 ? 0.4 : 0.7) }
        let cMajor = [48, 52, 55, 60, 64].enumerated().map { note(0.5 + Double($0) * 0.006, $1, amplitude: $1 > 56 ? 0.4 : 0.7) }
        #expect(clean(notes, chord.map { (0.5, $0) }).map(\.pitch) == chord)
        #expect(clean(cMajor, []).map(\.pitch) == [48, 52, 55, 60, 64])
    }

    @Test func handlesNotesAtTheEdgesOfTheAudio() {
        let notes = [note(0, 45), note(0.1, 45), note(3.99, 45, length: 1), note(9, 45)]
        #expect(clean(notes, [(0, 45)]).first?.start == 0)
        #expect(clean([], []).isEmpty)
    }
}
