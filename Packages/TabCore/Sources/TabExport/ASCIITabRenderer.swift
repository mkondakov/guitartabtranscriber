import Foundation
import TabCore

/// Renders a Tablature as classic ASCII tab, one column per grid step, bar lines per measure.
/// With the header, each line starts with its time in the recording. Guessed chords, if any, go above the staff: the name, and the shape below it.
public struct ASCIITabRenderer: Sendable {
    public var measuresPerLine: Int
    public var includeHeader: Bool

    public init(measuresPerLine: Int = 4, includeHeader: Bool = true) {
        self.measuresPerLine = max(1, measuresPerLine)
        self.includeHeader = includeHeader
    }

    public func render(_ tab: Tablature, title: String? = nil) -> String {
        let instrument = tab.instrument
        let stringCount = instrument.tuning.stringCount
        var lines: [String] = []

        if includeHeader {
            if let title { lines.append(title) }
            let capo = instrument.capo > 0 ? "Capo \(instrument.capo)" : "No capo"
            lines.append("Tuning: \(instrument.tuning.name) | \(capo) | Tempo: \(Int(tab.grid.bpm.rounded())) BPM | \(tab.grid.beatsPerMeasure)/4")
            lines.append("")
        }
        guard !tab.events.isEmpty else {
            lines.append("(no notes)")
            return lines.joined(separator: "\n") + "\n"
        }

        let spm = tab.grid.stepsPerMeasure
        func floorDiv(_ a: Int, _ b: Int) -> Int { a >= 0 ? a / b : -((-a + b - 1) / b) }
        let firstMeasure = floorDiv(tab.events.map(\.gridIndex).min()!, spm)
        let lastMeasure = floorDiv(tab.events.map(\.gridIndex).max()!, spm)

        // fret text per (step, string)
        var cells: [Int: [Int: String]] = [:]
        for event in tab.events {
            for note in event.notes {
                cells[event.gridIndex, default: [:]][note.position.string] = String(note.position.fret)
            }
        }

        let chords = Dictionary(tab.chords.map { ($0.gridIndex, $0) }, uniquingKeysWith: { first, _ in first })
        let labels = instrument.tuning.stringLabels
        let labelWidth = labels.map(\.count).max() ?? 1
        let paddedLabels = labels.map { $0.padding(toLength: labelWidth, withPad: " ", startingAt: 0) }

        var measure = firstMeasure
        while measure <= lastMeasure {
            let lineMeasures = measure..<min(measure + measuresPerLine, lastMeasure + 1)
            var rows = paddedLabels.map { $0 + "|" }
            var names = "", shapes = ""
            for m in lineMeasures {
                for step in (m * spm)..<((m + 1) * spm) {
                    if let chord = chords[step] {
                        // Make room if the previous chord's label reaches this far.
                        let taken = max(names.count, shapes.count)
                        if taken > 0, taken >= rows[0].count {
                            for s in 0..<stringCount { rows[s] += String(repeating: "-", count: taken + 1 - rows[s].count) }
                        }
                        let shape = chord.voicing?.description ?? ""
                        let indent = rows[0].count + max(0, (shape.count - chord.name.count) / 2)
                        names = names.padding(toLength: indent, withPad: " ", startingAt: 0) + chord.name
                        if !shape.isEmpty { shapes = shapes.padding(toLength: rows[0].count, withPad: " ", startingAt: 0) + shape }
                    }
                    let column = cells[step] ?? [:]
                    let width = column.values.map(\.count).max() ?? 1
                    for s in 0..<stringCount {
                        let text = column[s] ?? ""
                        rows[s] += text + String(repeating: "-", count: width - text.count + 1)
                    }
                }
                for s in 0..<stringCount { rows[s] += "|" }
            }
            if includeHeader {
                let seconds = Int(max(0, tab.grid.time(forGridIndex: measure * spm)))
                lines.append(String(format: "%d:%02d", seconds / 60, seconds % 60))
            }
            if !names.isEmpty { lines.append(names) }
            if !shapes.isEmpty { lines.append(shapes) }
            lines.append(contentsOf: rows)
            lines.append("")
            measure = lineMeasures.upperBound
        }

        if !tab.droppedNotes.isEmpty {
            lines.append("(\(tab.droppedNotes.count) note(s) could not be placed on the instrument)")
        }
        if !tab.simplifiedNotes.isEmpty {
            lines.append("(simplified: \(tab.simplifiedNotes.count) unlikely note(s) left out)")
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
