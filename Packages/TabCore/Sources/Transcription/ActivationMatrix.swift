import Foundation

/// Row-major (time × frequency-bin) Float32 matrix, the shape of every Basic Pitch output.
public struct ActivationMatrix: Equatable, Sendable {
    public private(set) var frames: Int
    public let bins: Int
    public var values: [Float]

    public init(frames: Int, bins: Int, values: [Float]) {
        precondition(values.count == frames * bins, "values.count must equal frames * bins")
        self.frames = frames
        self.bins = bins
        self.values = values
    }

    public init(frames: Int, bins: Int, repeating value: Float = 0) {
        self.init(frames: frames, bins: bins, values: [Float](repeating: value, count: frames * bins))
    }

    @inline(__always)
    public subscript(frame: Int, bin: Int) -> Float {
        get { values[frame * bins + bin] }
        set { values[frame * bins + bin] = newValue }
    }

    public var max: Float { values.max() ?? 0 }

    /// Rows `range` as a new matrix.
    public func rows(_ range: Range<Int>) -> ActivationMatrix {
        ActivationMatrix(frames: range.count, bins: bins, values: Array(values[(range.lowerBound * bins)..<(range.upperBound * bins)]))
    }

    public mutating func appendRows(of other: ActivationMatrix) {
        precondition(other.bins == bins)
        values.append(contentsOf: other.values)
        frames += other.frames
    }

    public mutating func truncate(toFrames count: Int) {
        guard count < frames else { return }
        values.removeLast((frames - count) * bins)
        frames = Swift.max(0, count)
    }
}

/// The three heads of the Basic Pitch network for one stretch of audio.
public struct BasicPitchOutput: Equatable, Sendable {
    /// Note (frame) activations, 88 bins (A0…C8).
    public var notes: ActivationMatrix
    /// Onset activations, 88 bins.
    public var onsets: ActivationMatrix
    /// Pitch contour, 264 bins (3 per semitone).
    public var contours: ActivationMatrix

    public init(notes: ActivationMatrix, onsets: ActivationMatrix, contours: ActivationMatrix) {
        self.notes = notes
        self.onsets = onsets
        self.contours = contours
    }
}
