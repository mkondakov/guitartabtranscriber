import AVFoundation
import Foundation
import os
import TabCore

/// Real-time playback of the original audio, the isolated guitar and the tab synth.
///
/// All three are mixed inside one `AVAudioSourceNode` from a shared read position
/// (`MixerState`), then slowed down without pitch change by `AVAudioUnitTimePitch`.
/// Because there is a single read position, the tracks cannot drift apart after
/// seeks, loops or speed changes. The position also serves as the master clock for the UI and
/// for keeping a video in step.
public final class PlaybackSession: @unchecked Sendable {
    public let sampleRate: Double
    private let state: OSAllocatedUnfairLock<MixerState>
    private let engine = AVAudioEngine()
    private let timePitch = AVAudioUnitTimePitch()
    private var sourceNode: AVAudioSourceNode!

    public init(sampleRate: Double = 44_100) {
        self.sampleRate = sampleRate
        self.state = OSAllocatedUnfairLock(initialState: MixerState(sampleRate: sampleRate))
        let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2)!
        let state = self.state
        sourceNode = AVAudioSourceNode(format: format) { _, _, frameCount, audioBufferList -> OSStatus in
            let buffers = UnsafeMutableAudioBufferListPointer(audioBufferList)
            guard buffers.count >= 2,
                  let l = buffers[0].mData?.assumingMemoryBound(to: Float.self),
                  let r = buffers[1].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            state.withLock { $0.render(frameCount: Int(frameCount), left: l, right: r) }
            return noErr
        }
        engine.attach(sourceNode)
        engine.attach(timePitch)
        engine.connect(sourceNode, to: timePitch, format: format)
        engine.connect(timePitch, to: engine.mainMixerNode, format: format)
        engine.prepare()
    }

    deinit { engine.stop() }

    // MARK: Content

    public func setTrack(_ id: TrackID, _ signal: AudioSignal?) {
        let track = signal.map { PlaybackTrack($0) }
        precondition(signal == nil || abs(signal!.sampleRate - sampleRate) < 0.5, "resample tracks to \(sampleRate) Hz first")
        state.withLock { $0.setTrack(id, track) }
    }

    public func setDuration(_ seconds: TimeInterval?) { state.withLock { $0.setDuration(seconds) } }

    public func hasTrack(_ id: TrackID) -> Bool { state.withLock { $0.tracks[id] != nil } }

    // MARK: Transport

    public func play() throws {
        if !engine.isRunning { try engine.start() }
        state.withLock {
            if $0.reachedEnd || $0.position >= $0.length { $0.seek(toFrame: $0.loop?.lowerBound ?? 0) }
            $0.isPlaying = true
        }
    }

    public func pause() {
        state.withLock { $0.isPlaying = false }
    }

    public func stop() {
        pause()
        engine.stop()
    }

    public var isPlaying: Bool { state.withLock { $0.isPlaying } }

    public func seek(to seconds: TimeInterval) { state.withLock { $0.seek(to: seconds) } }

    /// 0.25…2.0; pitch is preserved.
    public var rate: Float {
        get { timePitch.rate }
        set { timePitch.rate = max(0.25, min(2, newValue)) }
    }

    public func setLoop(_ region: ClosedRange<TimeInterval>?) { state.withLock { $0.setLoop(region) } }
    public var loop: ClosedRange<TimeInterval>? { state.withLock { $0.loopRegion } }

    public func setMix(_ mix: TrackMix, for id: TrackID) { state.withLock { $0.mix[id] = mix } }

    // MARK: Clock

    public var duration: TimeInterval { state.withLock { $0.duration } }

    /// Position the listener is hearing now: read position minus what is still buffered in the output.
    public var currentTime: TimeInterval {
        let (t, playing) = state.withLock { ($0.currentTime, $0.isPlaying) }
        guard playing else { return t }
        let latency = engine.outputNode.presentationLatency
        return max(0, t - latency * Double(timePitch.rate))
    }

    /// Snapshot for tests/diagnostics.
    public var mixerState: MixerState { state.withLock { $0 } }
}
