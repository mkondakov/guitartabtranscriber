import Foundation
import TabCore

/// Converts Basic Pitch activations into note events.
///
/// Faithful Swift port of `output_to_notes_polyphonic`, `get_infered_onsets`,
/// `constrain_frequency` and `get_pitch_bends` from `basic_pitch/note_creation.py`
/// (Apache-2.0, Copyright 2022 Spotify AB). Numeric behaviour matches the reference,
/// including tie-breaking order, so thresholds tuned for the Python tool carry over.
public struct BasicPitchNoteDecoder: Sendable {
    public struct Parameters: Hashable, Sendable, Codable {
        /// Minimum onset activation to start a note (reference default 0.5).
        public var onsetThreshold: Float = 0.5
        /// Minimum frame activation to keep a note sounding (reference default 0.3).
        public var frameThreshold: Float = 0.3
        /// Shortest note in milliseconds (reference default 127.7 ms ≈ 11 frames).
        public var minimumNoteLengthMs: Double = 127.7
        public var inferOnsets = true
        public var melodiaTrick = true
        public var includePitchBends = true
        /// Ignore activity below / above these frequencies (Hz). Nil = no limit.
        public var minimumFrequency: Double?
        public var maximumFrequency: Double?
        public var energyTolerance = 11

        public init() {}

        /// Reasonable defaults for a 6-string guitar (E2 ≈ 82 Hz … fret 24 on high E ≈ 1319 Hz).
        public static var guitar: Parameters {
            var p = Parameters()
            p.minimumFrequency = 75
            p.maximumFrequency = 1400
            return p
        }

        var minimumNoteFrames: Int {
            Int((minimumNoteLengthMs / 1000 * (BasicPitchConstants.sampleRate / Double(BasicPitchConstants.fftHop))).rounded())
        }
    }

    public var parameters: Parameters

    public init(parameters: Parameters = Parameters()) {
        self.parameters = parameters
    }

    private static let maxFreqIndex = 87

    // MARK: Public API

    public func notes(from output: BasicPitchOutput) -> [NoteEvent] {
        let raw = framesToNotes(frames: output.notes, onsets: output.onsets)
        let times = BasicPitchWindowing.frameTimes(count: output.contours.frames)
        return raw.map { note in
            let bends = parameters.includePitchBends ? pitchBends(contours: output.contours, note: note) : nil
            return NoteEvent(
                start: times[note.startFrame],
                end: times[min(note.endFrame, times.count - 1)],
                pitch: note.pitch,
                amplitude: note.amplitude,
                pitchBends: bends
            )
        }
        .sorted { ($0.start, $0.pitch) < ($1.start, $1.pitch) }
    }

    public struct FrameNote: Equatable, Sendable {
        public var startFrame: Int
        public var endFrame: Int
        public var pitch: Int
        public var amplitude: Float
    }

    /// Port of `output_to_notes_polyphonic`. Returns notes in frame units, in discovery order.
    public func framesToNotes(frames inputFrames: ActivationMatrix, onsets inputOnsets: ActivationMatrix) -> [FrameNote] {
        precondition(inputFrames.frames == inputOnsets.frames && inputFrames.bins == inputOnsets.bins)
        let nFrames = inputFrames.frames
        let nBins = inputFrames.bins
        guard nFrames > 2 else { return [] }

        var (onsets, frames) = Self.constrainFrequency(
            onsets: inputOnsets, frames: inputFrames,
            maxFrequency: parameters.maximumFrequency, minFrequency: parameters.minimumFrequency
        )
        if parameters.inferOnsets {
            onsets = Self.inferredOnsets(onsets: onsets, frames: frames)
        }

        let onsetThreshold = parameters.onsetThreshold
        let frameThreshold = parameters.frameThreshold
        let minNoteLength = parameters.minimumNoteFrames
        let energyTol = parameters.energyTolerance

        // Local maxima along time (scipy.signal.argrelmax, axis=0, mode="clip"), above threshold.
        var onsetCells: [(t: Int, f: Int)] = []
        for t in 1..<(nFrames - 1) {
            for f in 0..<nBins {
                let v = onsets[t, f]
                if v > onsets[t - 1, f] && v > onsets[t + 1, f] && v >= onsetThreshold {
                    onsetCells.append((t, f))
                }
            }
        }

        var remaining = frames
        var notes: [FrameNote] = []

        // Walk onsets backwards in time (reversed row-major order, as the reference does).
        for (startIdx, freqIdx) in onsetCells.reversed() {
            if startIdx >= nFrames - 1 { continue }
            var i = startIdx + 1
            var k = 0
            while i < nFrames - 1 && k < energyTol {
                if remaining[i, freqIdx] < frameThreshold { k += 1 } else { k = 0 }
                i += 1
            }
            i -= k
            if i - startIdx <= minNoteLength { continue }

            for t in startIdx..<i {
                remaining[t, freqIdx] = 0
                if freqIdx < Self.maxFreqIndex { remaining[t, freqIdx + 1] = 0 }
                if freqIdx > 0 { remaining[t, freqIdx - 1] = 0 }
            }
            notes.append(FrameNote(startFrame: startIdx, endFrame: i, pitch: freqIdx + BasicPitchConstants.midiOffset,
                                   amplitude: Self.mean(frames, rows: startIdx..<i, bin: freqIdx)))
        }

        if parameters.melodiaTrick {
            // Remaining energy only ever goes down to zero, so "argmax of what is left" equals
            // "next cell of a list sorted once by value (desc) then row-major index (asc)
            // that has not been zeroed yet". Avoids a full matrix scan per note.
            var candidates: [Int] = []
            for idx in 0..<remaining.values.count where remaining.values[idx] > frameThreshold {
                candidates.append(idx)
            }
            candidates.sort { remaining.values[$0] != remaining.values[$1] ? remaining.values[$0] > remaining.values[$1] : $0 < $1 }

            for flat in candidates {
                guard remaining.values[flat] > frameThreshold else { continue }
                let iMid = flat / nBins
                let freqIdx = flat % nBins
                remaining[iMid, freqIdx] = 0

                func clear(_ t: Int) {
                    remaining[t, freqIdx] = 0
                    if freqIdx < Self.maxFreqIndex { remaining[t, freqIdx + 1] = 0 }
                    if freqIdx > 0 { remaining[t, freqIdx - 1] = 0 }
                }

                // forward pass
                var i = iMid + 1
                var k = 0
                while i < nFrames - 1 && k < energyTol {
                    if remaining[i, freqIdx] < frameThreshold { k += 1 } else { k = 0 }
                    clear(i)
                    i += 1
                }
                let iEnd = i - 1 - k

                // backward pass
                i = iMid - 1
                k = 0
                while i > 0 && k < energyTol {
                    if remaining[i, freqIdx] < frameThreshold { k += 1 } else { k = 0 }
                    clear(i)
                    i -= 1
                }
                let iStart = i + 1 + k

                if iEnd - iStart <= minNoteLength { continue }
                notes.append(FrameNote(startFrame: iStart, endFrame: iEnd, pitch: freqIdx + BasicPitchConstants.midiOffset,
                                       amplitude: Self.mean(frames, rows: iStart..<iEnd, bin: freqIdx)))
            }
        }
        return notes
    }

    // MARK: Helpers (ports)

    static func mean(_ m: ActivationMatrix, rows: Range<Int>, bin: Int) -> Float {
        guard !rows.isEmpty else { return 0 }
        var sum: Float = 0
        for t in rows { sum += m[t, bin] }
        return sum / Float(rows.count)
    }

    static func constrainFrequency(onsets: ActivationMatrix, frames: ActivationMatrix, maxFrequency: Double?, minFrequency: Double?) -> (ActivationMatrix, ActivationMatrix) {
        var onsets = onsets
        var frames = frames
        let bins = onsets.bins
        let minIdx = minFrequency.map { Int((PitchName.midi(for: $0) - Double(BasicPitchConstants.midiOffset)).rounded()) } ?? 0
        let maxIdx = maxFrequency.map { Int((PitchName.midi(for: $0) - Double(BasicPitchConstants.midiOffset)).rounded()) } ?? bins
        for t in 0..<onsets.frames {
            for f in 0..<bins where f < minIdx || f >= maxIdx {
                onsets[t, f] = 0
                frames[t, f] = 0
            }
        }
        return (onsets, frames)
    }

    /// Port of `get_infered_onsets` with n_diff = 2.
    static func inferredOnsets(onsets: ActivationMatrix, frames: ActivationMatrix, nDiff: Int = 2) -> ActivationMatrix {
        var diff = ActivationMatrix(frames: frames.frames, bins: frames.bins)
        for t in 0..<frames.frames {
            for f in 0..<frames.bins {
                var minDiff = Float.greatestFiniteMagnitude
                for n in 1...nDiff {
                    let previous: Float = t - n >= 0 ? frames[t - n, f] : 0
                    minDiff = min(minDiff, frames[t, f] - previous)
                }
                diff[t, f] = t < nDiff ? 0 : max(0, minDiff)
            }
        }
        let maxDiff = diff.max
        let maxOnset = onsets.max
        var result = onsets
        guard maxDiff > 0 else { return result }
        for idx in 0..<result.values.count {
            result.values[idx] = max(result.values[idx], maxOnset * diff.values[idx] / maxDiff)
        }
        return result
    }

    /// Port of `get_pitch_bends`: per-frame argmax of the Gaussian-weighted contour around the note,
    /// in 1/3-semitone units relative to the nominal pitch.
    func pitchBends(contours: ActivationMatrix, note: FrameNote, binsTolerance: Int = 25) -> [Int] {
        let windowLength = binsTolerance * 2 + 1
        let gaussian = (0..<windowLength).map { n -> Float in
            let x = (Double(n) - Double(windowLength - 1) / 2) / 5
            return Float(exp(-0.5 * x * x))
        }
        let hz = PitchName.frequency(for: Double(note.pitch))
        let freqIdx = Int((12.0 * Double(BasicPitchConstants.contourBinsPerSemitone) * log2(hz / BasicPitchConstants.baseFrequency)).rounded())
        let nBins = contours.bins
        let freqStart = max(freqIdx - binsTolerance, 0)
        let freqEnd = min(nBins, freqIdx + binsTolerance + 1)
        let gaussStart = max(0, binsTolerance - freqIdx)
        let pbShift = binsTolerance - max(0, binsTolerance - freqIdx)
        guard freqStart < freqEnd, note.startFrame < min(note.endFrame, contours.frames) else { return [] }

        return (note.startFrame..<min(note.endFrame, contours.frames)).map { t in
            var bestValue = -Float.greatestFiniteMagnitude
            var bestIdx = 0
            for (j, f) in (freqStart..<freqEnd).enumerated() {
                let value = contours[t, f] * gaussian[gaussStart + j]
                if value > bestValue { bestValue = value; bestIdx = j }
            }
            return bestIdx - pbShift
        }
    }
}
