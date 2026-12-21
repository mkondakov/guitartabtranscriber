import Foundation
import TabCore

/// How often the guessed chord may change.
public enum ChordChangeRate: String, CaseIterable, Identifiable, Hashable, Sendable, Codable {
    case perBar, perHalfBar, perBeat

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .perBar: "Once per bar"
        case .perHalfBar: "Twice per bar"
        case .perBeat: "Any beat"
        }
    }
}

/// Guesses the chords a passage is built around, treating short embellishments as decoration.
///
/// The song is cut into beats, and dynamic programming picks the segmentation (and a chord per
/// segment) with the best total score. A segment scores by how much of its sound belongs to the
/// chord, whether the chord's tones are all present, and whether the bass plays the root. Every
/// chord change costs something, so a passing note isn't worth a new chord but a real change is.
public struct ChordDetector: Sendable {
    public var changeRate: ChordChangeRate
    /// Cost of starting a new chord, in beats of perfect fit.
    public var changePenalty = 0.7
    /// Extra cost for changing off the bar line.
    public var offBarPenalty = 0.35
    /// Segments whose best chord fits worse than this get no chord.
    public var minimumFit = 0.25
    public var maxSegmentBeats = 8

    public init(changeRate: ChordChangeRate = .perHalfBar) { self.changeRate = changeRate }

    public struct Segment: Equatable, Sendable {
        /// Beats from the grid origin.
        public var beats: Range<Int>
        public var chord: Chord
    }

    private struct Candidate {
        var chord: Chord
        var tones: [Int]
        /// Penalty per chord tone when it isn't heard.
        var missing: [Double]
        /// Prefer the simpler chord when both explain the notes.
        var complexity: Double
    }

    private static let candidates: [Candidate] = (0..<12).flatMap { root in
        ChordQuality.allCases.map { quality in
            let missing: [Double]
            let complexity: Double
            switch quality {
            case .major, .minor: (missing, complexity) = ([0.25, 0.2, 0.1], 0)
            case .power: (missing, complexity) = ([0.25, 0.25], 0.08)
            case .sus2, .sus4: (missing, complexity) = ([0.25, 0.35, 0.15], 0.12)
            case .dominant7, .major7, .minor7: (missing, complexity) = ([0.25, 0.25, 0.1, 0.35], 0.08)
            case .diminished: (missing, complexity) = ([0.3, 0.3, 0.3], 0.15)
            case .halfDiminished: (missing, complexity) = ([0.3, 0.3, 0.3, 0.35], 0.2)
            case .augmented: (missing, complexity) = ([0.3, 0.3, 0.3], 0.25)
            }
            let chord = Chord(root: root, quality: quality)
            return Candidate(chord: chord, tones: chord.pitchClasses, missing: missing, complexity: complexity)
        }
    }

    public func detect(_ notes: [NoteEvent], grid: BeatGrid) -> [Segment] {
        guard let firstStart = notes.map(\.start).min(), let lastEnd = notes.map(\.end).max() else { return [] }
        func beat(_ time: TimeInterval) -> Int { Int(((time - grid.offset) / grid.beatDuration + 1e-6).rounded(.down)) }
        let bar = grid.beatsPerMeasure
        func floorToBar(_ b: Int) -> Int { b - ((b % bar) + bar) % bar }
        let origin = floorToBar(beat(grid.quantize(firstStart)))
        let count = beat(lastEnd) + 1 - origin
        guard count > 0 else { return [] }

        // Sound per beat: pitch classes, and the lowest note's pitch class (deep notes count most,
        // since the lowest note of a beat is often just the next picked string).
        var chroma = [[Double]](repeating: [Double](repeating: 0, count: 12), count: count)
        var lowest = [(pitch: Int, weight: Double)](repeating: (Int.max, 0), count: count)
        for note in notes {
            let start = grid.quantize(note.start)
            let end = max(note.end, start + grid.stepDuration)
            for b in max(0, beat(start) - origin)...max(0, min(count - 1, beat(end) - origin)) {
                let t0 = grid.offset + Double(b + origin) * grid.beatDuration
                let from = max(start, t0), to = min(end, t0 + grid.beatDuration)
                guard to - from > 1e-6 else { continue }
                // Plucked strings decay, so a note matters most where it is struck.
                let weight = Double(note.amplitude) * (to - from) / grid.beatDuration * exp(-(from - start))
                chroma[b][((note.pitch % 12) + 12) % 12] += weight
                if note.pitch < lowest[b].pitch, weight > 0.02 { lowest[b] = (note.pitch, weight) }
            }
        }
        let energy = chroma.map { $0.reduce(0, +) }
        let sounding = energy.filter { $0 > 0 }.sorted()
        guard !sounding.isEmpty else { return [] }
        let typical = sounding[sounding.count / 2]
        let activity = energy.map { min(1, $0 / typical) }

        // Chords outside the song's key are slightly less likely.
        let scale = Self.scale(for: chroma)
        let keyPenalty = Self.candidates.map { $0.tones.allSatisfy(scale.contains) ? 0 : 0.06 }

        // best[i]: score of the best segmentation of beats 0..<i.
        let step = switch changeRate {
        case .perBar: bar
        case .perHalfBar: bar.isMultiple(of: 2) ? bar / 2 : bar
        case .perBeat: 1
        }
        let boundaries = Array(stride(from: 0, to: count, by: step)) + [count]
        let maxBeats = max(maxSegmentBeats, 2 * bar)
        var best = [Double](repeating: -.infinity, count: boundaries.count)
        var back = [(from: Int, chord: Chord?)](repeating: (0, nil), count: boundaries.count)
        best[0] = 0
        for j in 1..<boundaries.count {
            var sum = [Double](repeating: 0, count: 12)
            var bass = [Double](repeating: 0, count: 12)
            var weight = 0.0
            var i = j - 1
            while i >= 0, boundaries[j] - boundaries[i] <= maxBeats {
                for b in boundaries[i]..<boundaries[i + 1] {
                    for pc in 0..<12 { sum[pc] += chroma[b][pc] }
                    if lowest[b].pitch != Int.max { bass[((lowest[b].pitch % 12) + 12) % 12] += lowest[b].weight * exp2(-Double(lowest[b].pitch - 40) / 6) }
                    weight += activity[b]
                }
                let (chord, fit) = bestChord(sum, bass: bass, keyPenalty: keyPenalty)
                let change = i == 0 ? 0 : changePenalty + (boundaries[i].isMultiple(of: bar) ? 0 : offBarPenalty)
                let score = best[i] + fit * weight - change
                if score > best[j] {
                    best[j] = score
                    back[j] = (i, chord)
                }
                i -= 1
            }
        }

        var segments: [Segment] = []
        var j = boundaries.count - 1
        while j > 0 {
            let (i, chord) = back[j]
            if let chord {
                let beats = (boundaries[i] + origin)..<(boundaries[j] + origin)
                if let next = segments.last, next.chord == chord, next.beats.lowerBound == beats.upperBound {
                    segments[segments.count - 1].beats = beats.lowerBound..<next.beats.upperBound
                } else {
                    segments.append(Segment(beats: beats, chord: chord))
                }
            }
            j = i
        }
        return segments.reversed()
    }

    /// Best chord for summed pitch-class weights; nil (at the threshold score) if nothing fits.
    private func bestChord(_ sum: [Double], bass: [Double], keyPenalty: [Double]) -> (Chord?, Double) {
        let total = sum.reduce(0, +)
        guard total > 1e-9, sum.filter({ $0 > total * 0.05 }).count >= 2 else { return (nil, minimumFit) }
        let bassTotal = max(1e-9, bass.reduce(0, +))
        var result: (Chord?, Double) = (nil, minimumFit)
        for (index, candidate) in Self.candidates.enumerated() {
            var inside = 0.0, penalty = candidate.complexity + keyPenalty[index], bassTone = 0.0
            for (k, pc) in candidate.tones.enumerated() {
                let share = sum[pc] / total
                inside += share
                // A tone counts as fully present from 8% of the sound.
                penalty += candidate.missing[k] * max(0, 1 - share / 0.08)
                bassTone += bass[pc] / bassTotal * (k == 0 ? 0.3 : 0.08)
            }
            let fit = 2 * inside - 1 + bassTone - penalty
            if fit > result.1 { result = (candidate.chord, fit) }
        }
        return result
    }

    /// Pitch classes of the major scale (or its relative minor) that covers most of the song.
    private static func scale(for chroma: [[Double]]) -> Set<Int> {
        let total = (0..<12).map { pc in chroma.reduce(0) { $0 + $1[pc] } }
        let major = [0, 2, 4, 5, 7, 9, 11]
        func coverage(_ tonic: Int) -> Double { major.reduce(0) { $0 + total[(tonic + $1) % 12] } }
        let tonic = (0..<12).max { coverage($0) < coverage($1) }!
        return Set(major.map { ($0 + tonic) % 12 })
    }
}
