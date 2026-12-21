import Foundation

/// A metric grid: tempo, the time of beat 0, and how finely beats are subdivided.
public struct BeatGrid: Hashable, Sendable, Codable {
    public var bpm: Double
    /// Time in seconds of grid index 0 (a downbeat).
    public var offset: TimeInterval
    /// Grid steps per beat (4 = sixteenth notes in 4/4).
    public var stepsPerBeat: Int
    public var beatsPerMeasure: Int

    public init(bpm: Double, offset: TimeInterval = 0, stepsPerBeat: Int = 4, beatsPerMeasure: Int = 4) {
        precondition(bpm > 0 && stepsPerBeat > 0 && beatsPerMeasure > 0)
        self.bpm = bpm
        self.offset = offset
        self.stepsPerBeat = stepsPerBeat
        self.beatsPerMeasure = beatsPerMeasure
    }

    public var beatDuration: TimeInterval { 60 / bpm }
    public var stepDuration: TimeInterval { beatDuration / Double(stepsPerBeat) }
    public var stepsPerMeasure: Int { stepsPerBeat * beatsPerMeasure }

    /// Nearest grid index for a time.
    public func gridIndex(for time: TimeInterval) -> Int {
        Int(((time - offset) / stepDuration).rounded())
    }

    public func time(forGridIndex index: Int) -> TimeInterval {
        offset + Double(index) * stepDuration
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
