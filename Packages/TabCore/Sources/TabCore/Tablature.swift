import Foundation

/// A place on the neck. `string` indexes `Tuning.strings` (0 = highest string), `fret` is relative to the capo.
public struct TabPosition: Hashable, Sendable, Codable, CustomStringConvertible {
    public var string: Int
    public var fret: Int

    public init(string: Int, fret: Int) {
        self.string = string
        self.fret = fret
    }

    public var isOpen: Bool { fret == 0 }
    public var description: String { "s\(string + 1)f\(fret)" }
}

public struct TabNote: Hashable, Sendable, Codable {
    public var note: NoteEvent
    public var position: TabPosition

    public init(note: NoteEvent, position: TabPosition) {
        self.note = note
        self.position = position
    }
}

/// Notes that start together (a single note or a chord), placed on the beat grid.
public struct TabEvent: Hashable, Sendable, Codable {
    /// Onset in seconds (of the earliest note in the slice).
    public var time: TimeInterval
    /// Index on the beat grid (in grid steps from the grid origin).
    public var gridIndex: Int
    public var notes: [TabNote]

    public init(time: TimeInterval, gridIndex: Int, notes: [TabNote]) {
        self.time = time
        self.gridIndex = gridIndex
        self.notes = notes
    }

    /// Lowest fretted (non-open) fret, i.e. where the index finger sits. Nil if all strings are open.
    public var handPosition: Int? { notes.map(\.position.fret).filter { $0 > 0 }.min() }
}

public struct Tablature: Hashable, Sendable, Codable {
    public var instrument: Instrument
    public var grid: BeatGrid
    public var events: [TabEvent]
    /// Notes that could not be placed on the instrument (out of range, or too many simultaneous notes).
    public var droppedNotes: [NoteEvent]
    /// Notes left out because no one would play them there; empty unless simplification is on.
    public var simplifiedNotes: [NoteEvent] = []
    /// Guessed chords in time order; empty unless chord guessing is on.
    public var chords: [ChordSpan]

    public init(instrument: Instrument, grid: BeatGrid, events: [TabEvent], droppedNotes: [NoteEvent] = [], chords: [ChordSpan] = []) {
        self.instrument = instrument
        self.grid = grid
        self.events = events
        self.droppedNotes = droppedNotes
        self.chords = chords
    }

    public var allNotes: [TabNote] { events.flatMap(\.notes) }
}
