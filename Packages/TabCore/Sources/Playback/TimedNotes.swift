import Foundation
import TabCore

/// A tab note flattened for playback and drawing: where it sits in the source recording and on the neck.
public struct TimedNote: Hashable, Sendable, Identifiable {
    public var id: Int
    public var start: TimeInterval
    public var end: TimeInterval
    public var pitch: Int
    public var velocity: Int
    public var string: Int
    public var fret: Int

    public init(id: Int, start: TimeInterval, end: TimeInterval, pitch: Int, velocity: Int, string: Int, fret: Int) {
        self.id = id
        self.start = start
        self.end = end
        self.pitch = pitch
        self.velocity = velocity
        self.string = string
        self.fret = fret
    }

    public func contains(_ time: TimeInterval) -> Bool { start <= time && time < end }
}

/// Sorted note list with fast "what is sounding at time t" and range queries.
///
/// Notes keep their real start/end times from the recording (not grid-quantized), so the
/// timeline and playback stay aligned with the audio even when the tempo estimate is off.
public struct NoteTimeIndex: Sendable, Equatable {
    public let notes: [TimedNote]
    private let maxDuration: TimeInterval

    public init(notes: [TimedNote]) {
        self.notes = notes.sorted { ($0.start, $0.string) < ($1.start, $1.string) }
        self.maxDuration = notes.map { $0.end - $0.start }.max() ?? 0
    }

    /// Notes of a tab, with durations clamped to `minimumDuration...maximumDuration` so blips stay
    /// visible/audible and ringing notes don't smear forever.
    public init(tablature: Tablature, minimumDuration: TimeInterval = 0.08, maximumDuration: TimeInterval = 4) {
        var id = 0
        var notes: [TimedNote] = []
        for event in tablature.events {
            for tabNote in event.notes {
                let n = tabNote.note
                let length = min(max(n.duration, minimumDuration), maximumDuration)
                notes.append(TimedNote(id: id, start: n.start, end: n.start + length, pitch: n.pitch, velocity: n.velocity,
                                       string: tabNote.position.string, fret: tabNote.position.fret))
                id += 1
            }
        }
        self.init(notes: notes)
    }

    public var isEmpty: Bool { notes.isEmpty }
    public var endTime: TimeInterval { notes.map(\.end).max() ?? 0 }

    /// Index of the first note whose start is >= time.
    func lowerBound(_ time: TimeInterval) -> Int {
        var lo = 0, hi = notes.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if notes[mid].start < time { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    /// Notes overlapping `range` (any part of the note inside it), in start order.
    public func notes(overlapping range: ClosedRange<TimeInterval>) -> [TimedNote] {
        let first = lowerBound(range.lowerBound - maxDuration)
        let last = lowerBound(nextUp(range.upperBound))
        guard first < last else { return [] }
        return notes[first..<last].filter { $0.end > range.lowerBound && $0.start <= range.upperBound }
    }

    /// Notes sounding at `time`.
    public func active(at time: TimeInterval) -> [TimedNote] {
        let first = lowerBound(time - maxDuration)
        let last = lowerBound(nextUp(time))
        guard first < last else { return [] }
        return notes[first..<last].filter { $0.contains(time) }
    }

    /// Start time of the next note strictly after `time`.
    public func nextOnset(after time: TimeInterval) -> TimeInterval? {
        let i = lowerBound(nextUp(time))
        return i < notes.count ? notes[i].start : nil
    }

    private func nextUp(_ t: TimeInterval) -> TimeInterval { t.nextUp }
}

/// MIDI-style note on/off list for the synthesizer.
public enum SynthScore {
    public struct Event: Equatable, Sendable {
        public var time: TimeInterval
        public var pitch: Int
        public var velocity: Int
        public var isNoteOn: Bool
    }

    /// Sorted events. At equal times note-offs come first so repeated pitches retrigger;
    /// overlapping notes of the same pitch are cut when the next one starts (one voice per pitch).
    public static func events(for index: NoteTimeIndex) -> [Event] {
        var events: [Event] = []
        var lastByPitch: [Int: Int] = [:] // pitch -> index of its pending note-off in `events`
        for note in index.notes {
            if let off = lastByPitch[note.pitch], events[off].time > note.start {
                events[off].time = note.start
            }
            events.append(Event(time: note.start, pitch: note.pitch, velocity: note.velocity, isNoteOn: true))
            events.append(Event(time: note.end, pitch: note.pitch, velocity: 0, isNoteOn: false))
            lastByPitch[note.pitch] = events.count - 1
        }
        return events.sorted { a, b in
            if a.time != b.time { return a.time < b.time }
            return !a.isNoteOn && b.isNoteOn
        }
    }
}
