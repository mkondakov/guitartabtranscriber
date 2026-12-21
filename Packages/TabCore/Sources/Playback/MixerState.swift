import Foundation
import TabCore

/// The three things you can listen to.
public enum TrackID: Int, CaseIterable, Sendable, Identifiable {
    case original, guitar, synth

    public var id: Int { rawValue }
    public var title: String {
        switch self {
        case .original: "Original"
        case .guitar: "Isolated guitar"
        case .synth: "Tab synth"
        }
    }
}

public struct TrackMix: Equatable, Sendable {
    public var volume: Float
    public var muted: Bool

    public init(volume: Float = 1, muted: Bool = false) {
        self.volume = volume
        self.muted = muted
    }

    public var gain: Float { muted ? 0 : max(0, volume) }
}

/// Stereo planar samples at the mixer's sample rate.
public struct PlaybackTrack: Sendable, Equatable {
    public var left: [Float]
    public var right: [Float]

    public init(left: [Float], right: [Float]) {
        precondition(left.count == right.count)
        self.left = left
        self.right = right
    }

    public init(_ signal: AudioSignal) {
        let stereo = signal.withChannelCount(2)
        self.init(left: stereo.channels[0], right: stereo.channels[1])
    }

    public var frameCount: Int { left.count }
}

/// Sample-accurate multitrack playback state: all tracks share one read position, so they can
/// never drift apart. Seek, loop and mute are plain state changes; `render` is called from the
/// audio thread (under a lock held by `PlaybackSession`).
public struct MixerState: Sendable {
    public let sampleRate: Double
    public private(set) var tracks: [TrackID: PlaybackTrack] = [:]
    public var mix: [TrackID: TrackMix] = Dictionary(uniqueKeysWithValues: TrackID.allCases.map { ($0, TrackMix()) })
    /// Read position in frames.
    public private(set) var position = 0
    public var isPlaying = false
    /// Frames to repeat (A–B loop). Wraps only when the playhead reaches the loop's end from inside it.
    public private(set) var loop: Range<Int>?
    /// Set when playback stopped because the end was reached.
    public private(set) var reachedEnd = false
    /// Length of the longest track (or an explicit duration).
    public private(set) var length = 0
    private var explicitLength: Int?

    public init(sampleRate: Double) {
        self.sampleRate = sampleRate
    }

    // MARK: Configuration

    public mutating func setTrack(_ id: TrackID, _ track: PlaybackTrack?) {
        tracks[id] = track
        updateLength()
    }

    /// Forces the timeline length (e.g. the source duration), regardless of the tracks.
    public mutating func setDuration(_ seconds: TimeInterval?) {
        explicitLength = seconds.map { frames($0) }
        updateLength()
    }

    private mutating func updateLength() {
        length = max(explicitLength ?? 0, tracks.values.map(\.frameCount).max() ?? 0)
        position = min(position, length)
        if let loop, loop.upperBound > length { self.loop = loop.lowerBound < length ? loop.lowerBound..<length : nil }
    }

    public mutating func seek(toFrame frame: Int) {
        position = max(0, min(length, frame))
        reachedEnd = false
    }

    public mutating func seek(to seconds: TimeInterval) { seek(toFrame: frames(seconds)) }

    public mutating func setLoop(_ region: ClosedRange<TimeInterval>?) {
        guard let region else { loop = nil; return }
        let a = max(0, min(length, frames(region.lowerBound)))
        let b = max(0, min(length, frames(region.upperBound)))
        loop = b > a ? a..<b : nil
    }

    // MARK: Time

    public var currentTime: TimeInterval { seconds(position) }
    public var duration: TimeInterval { seconds(length) }
    public func frames(_ seconds: TimeInterval) -> Int { Int((seconds * sampleRate).rounded()) }
    public func seconds(_ frames: Int) -> TimeInterval { Double(frames) / sampleRate }
    public var loopRegion: ClosedRange<TimeInterval>? { loop.map { seconds($0.lowerBound)...seconds($0.upperBound) } }

    // MARK: Rendering

    /// Mixes `frameCount` frames into the output pointers (overwriting them) and advances.
    public mutating func render(frameCount: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>) {
        left.update(repeating: 0, count: frameCount)
        right.update(repeating: 0, count: frameCount)
        guard isPlaying else { return }

        var written = 0
        while written < frameCount {
            if let loop, position == loop.upperBound {
                position = loop.lowerBound
            }
            if position >= length {
                isPlaying = false
                reachedEnd = true
                return
            }
            // Contiguous run up to the next boundary (loop end, media end, buffer end).
            var boundary = length
            if let loop, position < loop.upperBound { boundary = min(boundary, loop.upperBound) }
            let run = min(frameCount - written, boundary - position)

            for (id, track) in tracks {
                let gain = mix[id]?.gain ?? 0
                guard gain > 0, position < track.frameCount else { continue }
                let n = min(run, track.frameCount - position)
                track.left.withUnsafeBufferPointer { l in
                    track.right.withUnsafeBufferPointer { r in
                        for i in 0..<n {
                            left[written + i] += l[position + i] * gain
                            right[written + i] += r[position + i] * gain
                        }
                    }
                }
            }
            position += run
            written += run
        }
    }

    /// Array convenience for tests.
    public mutating func render(frameCount: Int) -> (left: [Float], right: [Float]) {
        var l = [Float](repeating: 0, count: frameCount)
        var r = [Float](repeating: 0, count: frameCount)
        l.withUnsafeMutableBufferPointer { lp in
            r.withUnsafeMutableBufferPointer { rp in
                render(frameCount: frameCount, left: lp.baseAddress!, right: rp.baseAddress!)
            }
        }
        return (l, r)
    }
}

/// Turns a user drag between two times into a valid A–B loop.
public enum LoopRegion {
    public static func make(from a: TimeInterval, to b: TimeInterval, duration: TimeInterval, minimumLength: TimeInterval = 0.25) -> ClosedRange<TimeInterval>? {
        let lo = max(0, min(a, b))
        let hi = min(duration, max(a, b))
        return hi - lo >= minimumLength ? lo...hi : nil
    }
}
