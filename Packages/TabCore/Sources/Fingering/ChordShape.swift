import Foundation
import TabCore

/// One way to play a slice of simultaneous notes: a position per note, all on distinct strings.
public struct ChordShape: Hashable, Sendable {
    /// Aligned with the slice's notes.
    public var positions: [TabPosition]

    public init(positions: [TabPosition]) {
        self.positions = positions
    }

    public var frettedFrets: [Int] { positions.map(\.fret).filter { $0 > 0 } }
    /// Lowest fretted fret (index-finger position); nil if only open strings.
    public var minFret: Int? { frettedFrets.min() }
    public var maxFret: Int? { frettedFrets.max() }
    /// Fret distance between the lowest and highest fretted note.
    public var span: Int { (maxFret ?? 0) - (minFret ?? 0) }
    /// Mean of fretted frets, nil if all open.
    public var centroid: Double? {
        let f = frettedFrets
        return f.isEmpty ? nil : Double(f.reduce(0, +)) / Double(f.count)
    }
    public var openCount: Int { positions.filter(\.isOpen).count }

    /// Number of unused strings between the highest and lowest string of the shape.
    public var stringGaps: Int {
        let strings = Set(positions.map(\.string))
        guard let lo = strings.min(), let hi = strings.max() else { return 0 }
        return (hi - lo + 1) - strings.count
    }
}

public struct FingeringConstraints: Hashable, Sendable, Codable {
    /// Largest allowed distance between fretted notes sounding together.
    public var maxFretSpan: Int = 4
    /// Keep at most this many cheapest shapes per slice before the dynamic program.
    public var maxCandidatesPerSlice: Int = 48

    public init(maxFretSpan: Int = 4, maxCandidatesPerSlice: Int = 48) {
        self.maxFretSpan = maxFretSpan
        self.maxCandidatesPerSlice = maxCandidatesPerSlice
    }
}

/// Enumerates playable shapes for a group of simultaneous pitches.
public enum ShapeEnumerator {
    /// All assignments of `pitches` to distinct strings within the fret-span limit.
    public static func shapes(for pitches: [Int], instrument: Instrument, constraints: FingeringConstraints) -> [ChordShape] {
        let options = pitches.map { instrument.positions(for: $0) }
        if options.contains(where: \.isEmpty) { return [] }
        // Try the most constrained notes first for better pruning, but report in input order.
        let order = options.indices.sorted { options[$0].count < options[$1].count }

        var results: [ChordShape] = []
        var current = [TabPosition?](repeating: nil, count: pitches.count)
        var usedStrings = Set<Int>()

        func recurse(_ depth: Int, minFret: Int?, maxFret: Int?) {
            if depth == order.count {
                results.append(ChordShape(positions: current.map { $0! }))
                return
            }
            let noteIndex = order[depth]
            for position in options[noteIndex] where !usedStrings.contains(position.string) {
                var lo = minFret, hi = maxFret
                if position.fret > 0 {
                    lo = Swift.min(lo ?? position.fret, position.fret)
                    hi = Swift.max(hi ?? position.fret, position.fret)
                    if hi! - lo! > constraints.maxFretSpan { continue }
                }
                usedStrings.insert(position.string)
                current[noteIndex] = position
                recurse(depth + 1, minFret: lo, maxFret: hi)
                current[noteIndex] = nil
                usedStrings.remove(position.string)
            }
        }
        recurse(0, minFret: nil, maxFret: nil)
        return results
    }
}
