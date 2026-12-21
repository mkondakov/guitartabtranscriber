import Foundation

/// A metric grid: where the beats fall in time and how finely they are subdivided. The beats are
/// either evenly spaced from `offset`, or follow a player whose tempo varies (`beatTimes`).
public struct BeatGrid: Hashable, Sendable, Codable {
    /// Tempo; the typical one if it varies.
    public var bpm: Double
    /// Time in seconds of grid index 0 (a downbeat).
    public let offset: TimeInterval
    /// Grid steps per beat (4 = sixteenth notes in 4/4).
    public var stepsPerBeat: Int
    public var beatsPerMeasure: Int
    /// Ascending times of beats 0, 1, 2…; empty for an even tempo. Beats outside are spaced by `bpm`.
    public let beatTimes: [TimeInterval]

    public init(bpm: Double, offset: TimeInterval = 0, stepsPerBeat: Int = 4, beatsPerMeasure: Int = 4) {
        precondition(bpm > 0 && stepsPerBeat > 0 && beatsPerMeasure > 0)
        self.bpm = bpm
        self.offset = offset
        self.stepsPerBeat = stepsPerBeat
        self.beatsPerMeasure = beatsPerMeasure
        beatTimes = []
    }

    /// A grid through the given beats, the first of which is a downbeat.
    public init(bpm: Double, beatTimes: [TimeInterval], stepsPerBeat: Int = 4, beatsPerMeasure: Int = 4) {
        precondition(bpm > 0 && stepsPerBeat > 0 && beatsPerMeasure > 0 && !beatTimes.isEmpty)
        precondition(zip(beatTimes, beatTimes.dropFirst()).allSatisfy { $0 < $1 })
        self.bpm = bpm
        self.beatTimes = beatTimes
        offset = beatTimes[0]
        self.stepsPerBeat = stepsPerBeat
        self.beatsPerMeasure = beatsPerMeasure
    }

    /// Typical length of a beat.
    public var beatDuration: TimeInterval { 60 / bpm }
    /// Typical length of a grid step.
    public var stepDuration: TimeInterval { beatDuration / Double(stepsPerBeat) }
    public var stepsPerMeasure: Int { stepsPerBeat * beatsPerMeasure }

    /// Position of a time in beats from the grid origin.
    public func beat(at time: TimeInterval) -> Double {
        guard let first = beatTimes.first, let last = beatTimes.last, time > first else { return (time - offset) / beatDuration }
        guard time < last else { return Double(beatTimes.count - 1) + (time - last) / beatDuration }
        var low = 0, high = beatTimes.count - 1 // beatTimes[low] <= time < beatTimes[high]
        while high - low > 1 {
            let middle = (low + high) / 2
            if beatTimes[middle] <= time { low = middle } else { high = middle }
        }
        return Double(low) + (time - beatTimes[low]) / (beatTimes[high] - beatTimes[low])
    }

    /// Time of a position in beats from the grid origin.
    public func time(atBeat beat: Double) -> TimeInterval {
        guard let last = beatTimes.last, beat > 0 else { return offset + beat * beatDuration }
        let index = Int(beat)
        guard index < beatTimes.count - 1 else { return last + (beat - Double(beatTimes.count - 1)) * beatDuration }
        return beatTimes[index] + (beat - Double(index)) * (beatTimes[index + 1] - beatTimes[index])
    }

    /// Nearest grid index for a time.
    public func gridIndex(for time: TimeInterval) -> Int {
        Int((beat(at: time) * Double(stepsPerBeat)).rounded())
    }

    public func time(forGridIndex index: Int) -> TimeInterval {
        time(atBeat: Double(index) / Double(stepsPerBeat))
    }

    /// Snaps a time to the nearest grid step.
    public func quantize(_ time: TimeInterval) -> TimeInterval {
        self.time(forGridIndex: gridIndex(for: time))
    }

    /// Duration snapped to a whole number of steps (at least one).
    public func quantizedSteps(forDuration duration: TimeInterval) -> Int {
        max(1, Int((duration / stepDuration).rounded()))
    }
}

/// Estimates tempo and beat phase from note onsets.
///
/// Builds an onset-strength envelope at `frameRate`, autocorrelates it over the allowed
/// BPM range and weights each lag with a log-normal prior centred on `preferredBPM`
/// (resolving half/double-tempo ambiguity towards musically common tempi).
public struct TempoEstimator: Sendable {
    public var minBPM: Double = 50
    public var maxBPM: Double = 200
    public var preferredBPM: Double = 110
    /// Width of the tempo prior in octaves.
    public var priorWidthOctaves: Double = 1.0
    public var frameRate: Double = 100

    public init() {}

    public struct Estimate: Equatable, Sendable {
        public var bpm: Double
        /// Time of a beat at or before the first onset.
        public var offset: TimeInterval
        /// Normalised autocorrelation at the chosen lag, 0...1 (rough confidence).
        public var confidence: Double
    }

    /// Tempo from the notes' onsets, corrected when the beat was taken twice too fast.
    public func estimate(notes: [NoteEvent]) -> Estimate? {
        guard let estimate = estimate(onsets: notes.map(\.start), weights: notes.map { Double($0.amplitude) }) else {
            return nil
        }
        return halved(estimate, notes: notes) ?? estimate
    }

    /// In a slow picked pattern the eighth notes are so even that they pass for beats. Two signs
    /// together give it away: nothing is played between the "beats", and the bass notes keep to
    /// every second one. Returns the estimate at half the tempo then, with the beat on the bass.
    private func halved(_ estimate: Estimate, notes: [NoteEvent]) -> Estimate? {
        guard estimate.bpm >= max(120, minBPM * 2) else { return nil }
        let period = 60 / estimate.bpm
        var attacks: [(time: Double, lowest: Int)] = []
        for note in notes.sorted(by: { $0.start < $1.start }) {
            if let last = attacks.last, note.start - last.time < 0.05 {
                attacks[attacks.count - 1].lowest = min(last.lowest, note.pitch)
            } else {
                attacks.append((note.start, note.pitch))
            }
        }

        // Count beats from one played beat to the next: a player drifts away from a fixed grid.
        let start = attacks.min { abs(phase($0.time, estimate, period)) < abs(phase($1.time, estimate, period)) }!
        var lowest: [Int: Int] = [:] // by beat
        var between = 0
        func follow(_ attacks: some Sequence<(time: Double, lowest: Int)>) {
            var beat = Int(((start.time - estimate.offset) / period).rounded())
            var time = start.time
            for attack in attacks {
                let distance = (attack.time - time) / period
                let steps = distance.rounded()
                if abs(distance - steps) > 1.0 / 3 { between += 1 }
                guard steps != 0, abs(distance - steps) < 0.25 else { continue }
                beat += Int(steps)
                time = attack.time
                lowest[beat] = attack.lowest
            }
        }
        lowest[Int(((start.time - estimate.offset) / period).rounded())] = start.lowest
        follow(attacks.filter { $0.time > start.time })
        follow(attacks.filter { $0.time < start.time }.reversed())

        var bass = [0, 0] // beats lower than their neighbours, on even and odd beats
        for (beat, pitch) in lowest {
            let neighbours = [lowest[beat - 1], lowest[beat + 1]].compactMap { $0 }
            if !neighbours.isEmpty, neighbours.allSatisfy({ $0 >= pitch }), neighbours.contains(where: { $0 > pitch }) {
                bass[beat & 1] += 1
            }
        }
        let total = bass[0] + bass[1]
        guard total >= 12, Double(between) <= 0.3 * Double(lowest.count), Double(bass.max()!) >= 0.75 * Double(total) else {
            return nil
        }
        var result = estimate
        result.bpm /= 2
        // `offset` is an even beat; it must stay at or before the first onset.
        if bass[1] > bass[0] { result.offset -= period }
        return result
    }

    /// Distance from the nearest beat, in beats.
    private func phase(_ time: TimeInterval, _ estimate: Estimate, _ period: Double) -> Double {
        let position = (time - estimate.offset) / period
        return position - position.rounded()
    }

    public func estimate(onsets: [TimeInterval], weights: [Double]? = nil) -> Estimate? {
        let sorted = zip(onsets, weights ?? Array(repeating: 1, count: onsets.count))
            .filter { $0.0 >= 0 }
            .sorted { $0.0 < $1.0 }
        guard sorted.count >= 4, let first = sorted.first?.0, let last = sorted.last?.0, last - first > 1 else {
            return nil
        }

        // Onset envelope, slightly smeared so jittered onsets still correlate.
        let n = Int((last - first) * frameRate) + 8
        var envelope = [Double](repeating: 0, count: n)
        let kernel: [Double] = [0.25, 0.6, 1, 0.6, 0.25]
        for (time, weight) in sorted {
            let center = Int(((time - first) * frameRate).rounded()) + 2
            for (k, value) in kernel.enumerated() {
                let idx = center + k - 2
                if idx >= 0 && idx < n { envelope[idx] += weight * value }
            }
        }
        let energy = envelope.reduce(0) { $0 + $1 * $1 }
        guard energy > 0 else { return nil }

        let minLag = max(1, Int((60 / maxBPM) * frameRate))
        let maxLag = min(n - 1, Int((60 / minBPM) * frameRate))
        guard minLag < maxLag else { return nil }

        var best: (score: Double, lag: Int, ac: Double) = (-1, minLag, 0)
        for lag in minLag...maxLag {
            var ac = 0.0
            for i in 0..<(n - lag) { ac += envelope[i] * envelope[i + lag] }
            // Unbiased: compensate for the shrinking overlap.
            ac = ac / energy * Double(n) / Double(n - lag)
            let bpm = 60 * frameRate / Double(lag)
            let octaves = log2(bpm / preferredBPM) / priorWidthOctaves
            let prior = exp(-0.5 * octaves * octaves)
            let score = ac * prior
            if score > best.score { best = (score, lag, ac) }
        }

        // Refine the lag to sub-frame precision with parabolic interpolation on the AC curve.
        func ac(_ lag: Int) -> Double {
            guard lag > 0 && lag < n else { return 0 }
            var sum = 0.0
            for i in 0..<(n - lag) { sum += envelope[i] * envelope[i + lag] }
            return sum / energy * Double(n) / Double(n - lag)
        }
        let (a, b, c) = (ac(best.lag - 1), ac(best.lag), ac(best.lag + 1))
        let denom = a - 2 * b + c
        let shift = denom != 0 ? max(-0.5, min(0.5, 0.5 * (a - c) / denom)) : 0
        let period = (Double(best.lag) + shift) / frameRate
        let bpm = 60 / period

        // Beat phase: maximise the circular mean of onsets modulo the period.
        var sx = 0.0, sy = 0.0
        for (time, weight) in sorted {
            let angle = 2 * Double.pi * (time - first) / period
            sx += weight * cos(angle)
            sy += weight * sin(angle)
        }
        var phase = atan2(sy, sx) / (2 * Double.pi) * period // in (-period/2, period/2]
        if phase < 0 { phase += period }
        var offset = first + phase
        while offset > first + 1e-6 { offset -= period }

        return Estimate(bpm: bpm, offset: offset, confidence: min(1, max(0, best.ac)))
    }
}

/// Groups notes whose onsets land on the same grid step into chords.
public enum NoteGrouper {
    public struct Slice: Equatable, Sendable {
        public var gridIndex: Int
        public var time: TimeInterval
        public var notes: [NoteEvent]

        public init(gridIndex: Int, time: TimeInterval, notes: [NoteEvent]) {
            self.gridIndex = gridIndex
            self.time = time
            self.notes = notes
        }
    }

    /// Returns slices ordered by time; notes inside a slice are ordered high to low pitch.
    /// Duplicate pitches inside a slice are merged (keeping the louder one).
    public static func slices(for notes: [NoteEvent], grid: BeatGrid) -> [Slice] {
        var buckets: [Int: [NoteEvent]] = [:]
        for note in notes { buckets[grid.gridIndex(for: note.start), default: []].append(note) }
        return buckets.keys.sorted().map { index in
            var byPitch: [Int: NoteEvent] = [:]
            for note in buckets[index]! {
                if let existing = byPitch[note.pitch], existing.amplitude >= note.amplitude { continue }
                byPitch[note.pitch] = note
            }
            let group = byPitch.values.sorted { $0.pitch > $1.pitch }
            return Slice(gridIndex: index, time: group.map(\.start).min()!, notes: group)
        }
    }
}
