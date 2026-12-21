import Foundation
import TabCore

/// Chooses a (string, fret) for every note so the whole passage is cheapest to play,
/// using a Viterbi search over per-slice shape candidates.
public struct FingeringOptimizer: Sendable {
    public var instrument: Instrument
    public var costModel: any FingeringCostModel
    public var constraints: FingeringConstraints
    /// Reward for each note played inside the held chord shape.
    public var chordShapeBonus = 10.0

    public init(instrument: Instrument, costModel: any FingeringCostModel, constraints: FingeringConstraints = FingeringConstraints()) {
        self.instrument = instrument
        self.costModel = costModel
        self.constraints = constraints
    }

    public struct Result: Sendable {
        /// One shape per input slice (aligned with `keptNotes`).
        public var shapes: [ChordShape]
        /// Notes of each slice that were actually placed (aligned with `shapes[i].positions`).
        public var keptNotes: [[NoteEvent]]
        /// Index into the input slices for each solved shape (slices with nothing playable are skipped).
        public var sliceIndices: [Int]
        public var droppedNotes: [NoteEvent]
        public var totalCost: Double
    }

    /// - Parameters:
    ///   - slices: groups of simultaneous notes, in time order.
    ///   - preferred: positions of the chord shape held during each slice (empty array = no chords).
    public func solve(_ slices: [NoteGrouper.Slice], preferred: [Set<TabPosition>] = []) -> Result {
        func cost(of shape: ChordShape, inSlice index: Int) -> Double {
            let own = costModel.shapeCost(shape)
            guard !preferred.isEmpty, !preferred[index].isEmpty else { return own }
            // A note far from the chord breaks the grip, so the chord no longer helps.
            let chordFrets = preferred[index].map(\.fret).filter { $0 > 0 }
            if let low = chordFrets.min(), let high = chordFrets.max(),
               shape.frettedFrets.contains(where: { $0 > low + constraints.maxFretSpan && $0 > high || $0 < high - constraints.maxFretSpan && $0 < low }) {
                return own
            }
            return own - chordShapeBonus * Double(shape.positions.count { preferred[index].contains($0) })
        }

        var candidates: [[ChordShape]] = []
        var kept: [[NoteEvent]] = []
        var dropped: [NoteEvent] = []
        var times: [TimeInterval] = []
        var sliceIndices: [Int] = []

        for (sliceIndex, slice) in slices.enumerated() {
            let (notes, shapes, lost) = playableShapes(for: slice.notes)
            dropped += lost
            guard !shapes.isEmpty else { continue }
            let ranked = shapes
                .map { ($0, cost(of: $0, inSlice: sliceIndex)) }
                .sorted { $0.1 < $1.1 }
                .prefix(constraints.maxCandidatesPerSlice)
                .map(\.0)
            candidates.append(ranked)
            kept.append(notes)
            times.append(slice.time)
            sliceIndices.append(sliceIndex)
        }
        guard !candidates.isEmpty else {
            return Result(shapes: [], keptNotes: [], sliceIndices: [], droppedNotes: dropped, totalCost: 0)
        }

        // Viterbi. Each state also remembers the hand position of its best path, so open-string
        // shapes (which have no position of their own) don't let the hand "teleport".
        var total = candidates[0].map { cost(of: $0, inSlice: sliceIndices[0]) }
        var hand: [Double?] = candidates[0].map(\.centroid)
        // When that hand position was last fretted: open strings in between leave time to move.
        var handTime = [TimeInterval](repeating: times[0], count: candidates[0].count)
        var back: [[Int]] = [Array(repeating: -1, count: candidates[0].count)]
        for i in 1..<candidates.count {
            var next = [Double](repeating: .infinity, count: candidates[i].count)
            var nextHand = [Double?](repeating: nil, count: candidates[i].count)
            var nextTime = [TimeInterval](repeating: times[i], count: candidates[i].count)
            var pointers = [Int](repeating: 0, count: candidates[i].count)
            for (j, shape) in candidates[i].enumerated() {
                let own = cost(of: shape, inSlice: sliceIndices[i])
                for k in candidates[i - 1].indices {
                    let candidate = total[k] + costModel.transitionCost(fromHandPosition: hand[k], to: shape, timeGap: times[i] - handTime[k]) + own
                    if candidate < next[j] {
                        next[j] = candidate
                        pointers[j] = k
                        nextHand[j] = shape.centroid ?? hand[k]
                        nextTime[j] = shape.centroid == nil ? handTime[k] : times[i]
                    }
                }
            }
            total = next
            hand = nextHand
            handTime = nextTime
            back.append(pointers)
        }

        var index = total.indices.min { total[$0] < total[$1] }!
        let totalCost = total[index]
        var path = [Int](repeating: 0, count: candidates.count)
        for i in stride(from: candidates.count - 1, through: 0, by: -1) {
            path[i] = index
            index = back[i][index]
        }
        return Result(
            shapes: path.enumerated().map { candidates[$0.offset][$0.element] },
            keptNotes: kept,
            sliceIndices: sliceIndices,
            droppedNotes: dropped,
            totalCost: totalCost
        )
    }

    /// Finds shapes for a slice, dropping notes (out of range first, then quietest) until one fits.
    func playableShapes(for notes: [NoteEvent]) -> (kept: [NoteEvent], shapes: [ChordShape], dropped: [NoteEvent]) {
        var dropped = notes.filter { instrument.positions(for: $0.pitch).isEmpty }
        var remaining = notes.filter { !instrument.positions(for: $0.pitch).isEmpty }
        if remaining.count > instrument.tuning.stringCount {
            let byLoudness = remaining.sorted { $0.amplitude > $1.amplitude }
            dropped += byLoudness.dropFirst(instrument.tuning.stringCount)
            remaining = Array(byLoudness.prefix(instrument.tuning.stringCount)).sorted { $0.pitch > $1.pitch }
        }
        while !remaining.isEmpty {
            let shapes = ShapeEnumerator.shapes(for: remaining.map(\.pitch), instrument: instrument, constraints: constraints)
            if !shapes.isEmpty { return (remaining, shapes, dropped) }
            let quietest = remaining.indices.min { remaining[$0].amplitude < remaining[$1].amplitude }!
            dropped.append(remaining.remove(at: quietest))
        }
        return ([], [], dropped)
    }
}
