import Foundation

/// Follows the beat of a player whose tempo varies.
///
/// Dynamic programming (after Ellis, 2007) finds the chain of beats that hits the most and the
/// strongest attacks while keeping each beat close to the typical length.
public struct BeatTracker: Sendable {
    /// Cost of uneven beats; higher = steadier.
    public var tightness = 30.0
    /// Beats may be this much shorter or longer than typical.
    public var flexibility = 0.7...1.4
    public var frameRate = 100.0

    public init() {}

    /// Beat times from the first note to the last, starting on a downbeat; empty if there is too little to follow.
    public func beats(for notes: [NoteEvent], bpm: Double, beatsPerMeasure: Int = 4) -> [TimeInterval] {
        let attacks = Self.attacks(notes)
        guard attacks.count >= 8, let first = attacks.first?.time, let last = attacks.last?.time else { return [] }
        let period = 60 / bpm * frameRate
        let shortest = max(1, Int(period * flexibility.lowerBound)), longest = Int(period * flexibility.upperBound)
        guard longest > shortest, (last - first) * frameRate > 4 * period else { return [] }

        // Attack strength over time. Low notes count more: the thumb keeps the beat.
        let margin = 4
        let count = Int((last - first) * frameRate) + 2 * margin
        var strength = [Double](repeating: 0, count: count)
        let kernel = [0.2, 0.5, 0.85, 1, 0.85, 0.5, 0.2]
        for attack in attacks {
            let center = Int(((attack.time - first) * frameRate).rounded()) + margin
            for (k, value) in kernel.enumerated() where strength.indices.contains(center + k - 3) {
                strength[center + k - 3] += attack.weight * value
            }
        }
        let active = strength.filter { $0 > 0 }
        let mean = active.reduce(0, +) / Double(active.count)

        let penalties = (shortest...longest).map { lag in
            let ratio = log(Double(lag) / period)
            return tightness * ratio * ratio
        }
        var best = [Double](repeating: 0, count: count)
        var previous = [Int](repeating: -1, count: count)
        for i in 0..<count {
            var top = 0.0
            for (k, penalty) in penalties.enumerated() {
                let j = i - shortest - k
                if j < 0 { break }
                if best[j] - penalty > top { (top, previous[i]) = (best[j] - penalty, j) }
            }
            best[i] = strength[i] / mean + top
        }
        var frame = (max(0, count - Int(1.5 * period))..<count).max { best[$0] < best[$1] }!
        var times: [TimeInterval] = []
        while frame >= 0 {
            times.append(first + Double(frame - margin) / frameRate)
            frame = previous[frame]
        }
        times.reverse()
        guard times.count >= 2 * beatsPerMeasure else { return [] }

        // Start on the last downbeat at or before the first note.
        let phase = downbeat(times, attacks: attacks, beatsPerMeasure: beatsPerMeasure)
        var lead = (beatsPerMeasure - phase) % beatsPerMeasure
        while times[0] - Double(lead) * 60 / bpm > first + 0.05 { lead += beatsPerMeasure }
        return (0..<lead).map { times[0] - Double(lead - $0) * 60 / bpm } + times
    }

    struct Attack { var time: TimeInterval; var notes: [NoteEvent]; var weight: Double }

    static func attacks(_ notes: [NoteEvent]) -> [Attack] {
        var groups: [Attack] = []
        for note in notes.sorted(by: { $0.start < $1.start }) {
            if let last = groups.last, note.start - last.time < 0.05 {
                groups[groups.count - 1].notes.append(note)
            } else {
                groups.append(Attack(time: note.start, notes: [note], weight: 0))
            }
        }
        for i in groups.indices {
            let sum = groups[i].notes.reduce(0) { $0 + Double($1.amplitude) }
            let hasBass = groups[i].notes.contains { $0.pitch <= 52 }
            groups[i].weight = sum.squareRoot() * (hasBass ? 1.5 : 1)
        }
        return groups
    }

    /// Which beat of the bar comes first in `beats`' numbering: the one where bass notes are struck
    /// and the harmony changes most.
    private func downbeat(_ beats: [TimeInterval], attacks: [Attack], beatsPerMeasure: Int) -> Int {
        var chroma = [[Double]](repeating: [Double](repeating: 0, count: 12), count: beats.count)
        var bass = [Double](repeating: 0, count: beats.count)
        var beat = 0
        for attack in attacks {
            while beat + 1 < beats.count, beats[beat + 1] <= attack.time + 0.07 { beat += 1 }
            for note in attack.notes { chroma[beat][((note.pitch % 12) + 12) % 12] += Double(note.amplitude) }
            if abs(attack.time - beats[beat]) < 0.12, let low = attack.notes.map(\.pitch).min() {
                bass[beat] = max(bass[beat], exp2(-Double(max(0, low - 40)) / 6))
            }
        }
        var score = [Double](repeating: 0, count: beatsPerMeasure)
        for b in beats.indices {
            var change = 0.0
            if b >= 2, b + 1 < beats.count {
                let before = (0..<12).map { chroma[b - 2][$0] + chroma[b - 1][$0] }
                let after = (0..<12).map { chroma[b][$0] + chroma[b + 1][$0] }
                let total = before.reduce(0, +) + after.reduce(0, +)
                if total > 0 { change = zip(before, after).reduce(0) { $0 + abs($1.0 - $1.1) } / total }
            }
            score[b % beatsPerMeasure] += bass[b] + change
        }
        return score.indices.max { score[$0] < score[$1] }!
    }
}
