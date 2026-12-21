import Foundation

/// Planar (non-interleaved) Float32 PCM audio held in memory.
public struct AudioSignal: Sendable, Equatable {
    /// One array per channel, all of equal length.
    public var channels: [[Float]]
    public var sampleRate: Double

    public init(channels: [[Float]], sampleRate: Double) {
        precondition(!channels.isEmpty, "AudioSignal needs at least one channel")
        precondition(Set(channels.map(\.count)).count == 1, "All channels must have the same length")
        self.channels = channels
        self.sampleRate = sampleRate
    }

    public init(mono samples: [Float], sampleRate: Double) {
        self.init(channels: [samples], sampleRate: sampleRate)
    }

    public var channelCount: Int { channels.count }
    public var frameCount: Int { channels[0].count }
    public var duration: TimeInterval { sampleRate > 0 ? Double(frameCount) / sampleRate : 0 }

    /// Average of all channels.
    public func downmixedToMono() -> AudioSignal {
        guard channelCount > 1 else { return self }
        var out = [Float](repeating: 0, count: frameCount)
        let scale = 1 / Float(channelCount)
        for channel in channels {
            for i in 0..<frameCount { out[i] += channel[i] * scale }
        }
        return AudioSignal(mono: out, sampleRate: sampleRate)
    }

    /// Duplicates a mono signal or downmixes a multichannel one to reach `count` channels.
    public func withChannelCount(_ count: Int) -> AudioSignal {
        if count == channelCount { return self }
        let mono = downmixedToMono().channels[0]
        return AudioSignal(channels: Array(repeating: mono, count: count), sampleRate: sampleRate)
    }

    /// Peak absolute sample value across all channels.
    public var peak: Float {
        channels.reduce(0) { max($0, $1.reduce(0) { max($0, abs($1)) }) }
    }
}
