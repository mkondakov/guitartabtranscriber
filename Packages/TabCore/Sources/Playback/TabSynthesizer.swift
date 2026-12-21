import AVFoundation
import AudioToolbox
import Foundation
import TabCore

/// Renders tab notes to audio with Apple's AUSampler, offline and faster than real time.
///
/// The result is a plain stereo track that plays through `PlaybackSession` next to the original
/// audio, so it is sample-locked to it by construction (no live MIDI scheduling to drift).
///
/// Sound source: a user-supplied SoundFont/DLS if given, otherwise the General MIDI DLS bank
/// that ships with macOS (`gs_instruments.dls`), program 25 "Acoustic Guitar (steel)".
public enum TabSynthesizer {
    public static let systemSoundBank = URL(fileURLWithPath: "/System/Library/Components/CoreAudio.component/Contents/Resources/gs_instruments.dls")

    public enum Program: UInt8, CaseIterable, Sendable {
        case nylonGuitar = 24, steelGuitar = 25, jazzGuitar = 26, cleanGuitar = 27, overdrivenGuitar = 29, distortionGuitar = 30

        public var title: String {
            switch self {
            case .nylonGuitar: "Nylon guitar"
            case .steelGuitar: "Steel-string guitar"
            case .jazzGuitar: "Jazz guitar"
            case .cleanGuitar: "Clean electric"
            case .overdrivenGuitar: "Overdriven guitar"
            case .distortionGuitar: "Distortion guitar"
            }
        }
    }

    public static func render(
        _ index: NoteTimeIndex,
        duration: TimeInterval,
        sampleRate: Double = 44_100,
        program: Program = .steelGuitar,
        soundBank: URL? = nil,
        gain: Float = 1.0
    ) throws -> AudioSignal {
        let events = SynthScore.events(for: index)
        let totalFrames = Int((max(duration, index.endTime) * sampleRate).rounded())
        guard totalFrames > 0 else { throw TabCoreError.emptyAudio }

        let engine = AVAudioEngine()
        let sampler = AVAudioUnitSampler()
        engine.attach(sampler)
        let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2)!
        engine.connect(sampler, to: engine.mainMixerNode, format: format)
        let maxChunk: AVAudioFrameCount = 4096
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: maxChunk)

        let bank = soundBank ?? systemSoundBank
        guard FileManager.default.fileExists(atPath: bank.path) else {
            throw TabCoreError.modelNotFound("sound bank \(bank.path)")
        }
        try sampler.loadSoundBankInstrument(
            at: bank, program: program.rawValue,
            bankMSB: UInt8(kAUSampler_DefaultMelodicBankMSB), bankLSB: UInt8(kAUSampler_DefaultBankLSB)
        )
        try engine.start()
        defer { engine.stop() }

        guard let buffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: maxChunk) else {
            throw TabCoreError.inference("cannot allocate render buffer")
        }
        var left = [Float](); left.reserveCapacity(totalFrames)
        var right = [Float](); right.reserveCapacity(totalFrames)

        var rendered = 0
        var next = 0
        while rendered < totalFrames {
            // Fire every event due at this frame, then render up to the next event (sample-accurate).
            while next < events.count, Int((events[next].time * sampleRate).rounded()) <= rendered {
                let e = events[next]
                let pitch = UInt8(clamping: max(0, min(127, e.pitch)))
                if e.isNoteOn {
                    sampler.startNote(pitch, withVelocity: UInt8(clamping: max(1, min(127, e.velocity))), onChannel: 0)
                } else {
                    sampler.stopNote(pitch, onChannel: 0)
                }
                next += 1
            }
            let nextEventFrame = next < events.count ? Int((events[next].time * sampleRate).rounded()) : totalFrames
            let count = max(1, min(Int(maxChunk), min(totalFrames, nextEventFrame) - rendered))
            let status = try engine.renderOffline(AVAudioFrameCount(count), to: buffer)
            guard status == .success else { throw TabCoreError.inference("synth render status \(status.rawValue)") }
            let n = Int(buffer.frameLength)
            let channels = buffer.floatChannelData!
            let stereo = Int(buffer.format.channelCount) > 1
            left.append(contentsOf: UnsafeBufferPointer(start: channels[0], count: n).lazy.map { $0 * gain })
            right.append(contentsOf: UnsafeBufferPointer(start: channels[stereo ? 1 : 0], count: n).lazy.map { $0 * gain })
            rendered += n
        }
        return AudioSignal(channels: [left, right], sampleRate: sampleRate)
    }
}
