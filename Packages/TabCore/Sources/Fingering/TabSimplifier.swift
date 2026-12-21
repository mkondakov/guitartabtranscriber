import Foundation
import TabCore

public struct SimplificationSettings: Hashable, Sendable, Codable {
    public var isEnabled = false
    /// Largest believable jump, in frets, from where the hand is to a note on its own.
    public var maxJump = 8

    public init(isEnabled: Bool = false, maxJump: Int = 8) {
        self.isEnabled = isEnabled
        self.maxJump = maxJump
    }
}

/// Finds notes nobody would play: a lone fret far from everything around it, like a 17 between open
/// chords. These are usually overtones the pitch tracker mistook for notes.
///
/// A far note is kept if its surroundings support it: a chord or lick up the neck has several notes
/// close together, a transcription error stands alone. Very long jumps need more than one supporting
/// chord or note in time, since stacked overtones can look like a single chord at fret 19.
public struct TabSimplifier: Sendable {
    public var maxJump: Int
    /// How far before and after a note to look, in seconds.
    public var window: TimeInterval = 2
    /// Supporting notes must be this close in time, in seconds.
    public var supportWindow: TimeInterval = 1
    /// Jumps this much longer than `maxJump` can't be justified by a single chord.
    public var extremeExtra = 3
    /// Notes this many frets apart belong to the same hand position.
    public var reach = 4

    /// A trip up the neck and back is quick if both moves take less than this, in seconds.
    public var quickMove: TimeInterval = 0.3
    public var instrument: Instrument
    public var constraints: FingeringConstraints

    public init(maxJump: Int = 8, instrument: Instrument = Instrument(), constraints: FingeringConstraints = FingeringConstraints()) {
        self.maxJump = maxJump
        self.instrument = instrument
        self.constraints = constraints
    }

    /// Notes that make the tab unrealistic: far notes nothing supports, and quick trips up the neck and back.
    public func outliers(in events: [TabEvent]) -> Set<NoteEvent> {
        farNotes(in: events).union(quickTrips(in: events))
    }

    /// One moment high on the neck between two low ones, with no time to move there and back.
    /// A change to a chord up the neck is fine; this is about jumping up for a single 16th note.
    /// Only the notes that can't be played where the hand already is are reported, the rest get re-fingered.
    func quickTrips(in events: [TabEvent]) -> Set<NoteEvent> {
        let fretted = events.filter { $0.handPosition != nil }
        guard fretted.count > 2 else { return [] }
        // Beyond a hand span; follows the user's strictness (5 frets at the default of 8).
        let limit = max(constraints.maxFretSpan, maxJump - 3)
        var result = Set<NoteEvent>()
        for i in 1..<(fretted.count - 1) {
            let (before, event, after) = (fretted[i - 1], fretted[i], fretted[i + 1])
            guard event.time - before.time < quickMove, after.time - event.time < quickMove else { continue }
            let around = (before.notes + after.notes).map(\.position.fret).filter { $0 > 0 }
            guard let low = around.min(), let high = around.max(), event.handPosition! - high >= limit else { continue }

            // Keep as many notes as fit in the current position, loudest first.
            let reachable = max(1, high - constraints.maxFretSpan)...(low + constraints.maxFretSpan)
            var kept: [NoteEvent] = []
            for note in event.notes.map(\.note).sorted(by: { $0.amplitude > $1.amplitude }) {
                let shapes = ShapeEnumerator.shapes(for: (kept + [note]).map(\.pitch), instrument: instrument, constraints: constraints)
                if shapes.contains(where: { $0.frettedFrets.allSatisfy(reachable.contains) }) { kept.append(note) } else { result.insert(note) }
            }
        }
        return result
    }

    func farNotes(in events: [TabEvent]) -> Set<NoteEvent> {
        struct Fretted { var time: TimeInterval; var note: TabNote }
        // Open strings say nothing about where the hand is.
        let fretted = events.flatMap { event in event.notes.filter { !$0.position.isOpen }.map { Fretted(time: event.time, note: $0) } }
        var result = Set<NoteEvent>()
        var low = 0
        for (i, item) in fretted.enumerated() {
            while fretted[low].time < item.time - window { low += 1 }
            let position = item.note.position
            // One hand position per moment (its lowest fret), so a stack of wrong notes has a single vote.
            var others: [TimeInterval: Int] = [:]
            var near: [Fretted] = []
            var j = low
            while j < fretted.count, fretted[j].time <= item.time + window {
                if j != i {
                    let other = fretted[j]
                    // The rest of the same chord can't vouch for where the hand came from.
                    if other.time != item.time { others[other.time] = min(others[other.time] ?? .max, other.note.position.fret) }
                    if abs(other.time - item.time) <= supportWindow, abs(other.note.position.fret - position.fret) <= reach { near.append(other) }
                }
                j += 1
            }
            if others.isEmpty {
                // Nothing fretted nearby: compare with the closest fretted notes on either side.
                for case let side? in [fretted[..<i].last { $0.time < item.time }, fretted[i...].first { $0.time > item.time }] {
                    others[side.time] = side.note.position.fret
                }
            }
            guard !others.isEmpty else { continue }

            let frets = others.values.sorted()
            let supported = near.count >= 2 && near.contains { $0.note.position != position }
            // Upwards only: overtone errors are too high, and a low chord after a high lick is normal.
            // With an even count, use the higher middle value (the more forgiving one).
            let jump = position.fret - frets[frets.count / 2]
            guard jump > maxJump else { continue }
            let sustained = Set(near.map(\.time)).subtracting([item.time]).count >= 1
            if supported, jump <= maxJump + extremeExtra || sustained { continue }
            result.insert(item.note.note)
        }
        return result
    }
}
