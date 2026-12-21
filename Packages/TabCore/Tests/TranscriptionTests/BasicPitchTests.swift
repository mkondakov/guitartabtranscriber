import AudioInput
import CoreML
import Foundation
import Testing
import TabCore
@testable import Transcription

typealias C = BasicPitchConstants

@Suite struct BasicPitchWindowingTests {
    @Test func constantsMatchReference() {
        #expect(C.annotationsFPS == 86)
        #expect(C.framesPerWindow == 172)
        #expect(C.windowSamples == 43_844)
        #expect(C.overlapSamples == 7_680)
        #expect(C.hopSamples == 36_164)
    }

    @Test func windowsArePaddedAndOverlapping() {
        let audio = (0..<100_000).map { Float($0) }
        let windows = BasicPitchWindowing.windows(for: audio)
        // padded length 103 840 → ceil(103840 / 36164) = 3 windows
        #expect(windows.count == 3)
        #expect(windows.allSatisfy { $0.count == C.windowSamples })
        #expect(windows[0][0..<3840].allSatisfy { $0 == 0 })
        #expect(windows[0][3840] == 0 && windows[0][3841] == 1)
        // second window starts hop samples later in the padded signal
        #expect(windows[1][0] == Float(C.hopSamples - 3840))
        // tail zero padded
        #expect(windows[2].last == 0)
    }

    @Test func unwrapTrimsOverlapAndTruncates() {
        let windows = (0..<3).map { w in
            ActivationMatrix(frames: 172, bins: 2, values: (0..<344).map { Float(w * 1000 + $0 / 2) })
        }
        let originalSamples = 100_000
        let unwrapped = BasicPitchWindowing.unwrap(windows, originalSampleCount: originalSamples)
        let expected = Int(Double(originalSamples) / Double(C.hopSamples) * 142)
        #expect(unwrapped.frames == expected)
        #expect(unwrapped[0, 0] == 15)          // first 15 frames of window 0 dropped
        #expect(unwrapped[142, 0] == 1015)      // window 1 starts after 142 kept frames
    }

    @Test func frameTimesFollowHopWithWindowCorrection() {
        let times = BasicPitchWindowing.frameTimes(count: 400)
        let hop = 256.0 / 22_050
        #expect(times[0] == 0)
        #expect(abs(times[100] - 100 * hop) < 1e-12)
        let windowOffset = hop * (172 - 43_844.0 / 256) + 0.0018
        #expect(abs(times[172] - (172 * hop - windowOffset)) < 1e-12)
        #expect(abs(times[350] - (350 * hop - 2 * windowOffset)) < 1e-12)
    }
}

@Suite struct BasicPitchNoteDecoderTests {
    /// 120 frames × 88 bins with a clear onset+sustain at `bin` and a frame-only (no onset) tone elsewhere.
    func syntheticOutput() -> (frames: ActivationMatrix, onsets: ActivationMatrix) {
        var frames = ActivationMatrix(frames: 120, bins: 88)
        var onsets = ActivationMatrix(frames: 120, bins: 88)
        for t in 10...40 { frames[t, 40] = 0.8 }   // MIDI 61, with onset
        onsets[10, 40] = 0.9
        for t in 60...90 { frames[t, 50] = 0.6 }   // MIDI 71, no onset head
        for t in 100...105 { frames[t, 30] = 0.9 } // too short
        onsets[100, 30] = 0.9
        return (frames, onsets)
    }

    @Test func onsetDrivenNoteAndMelodiaNote() {
        var params = BasicPitchNoteDecoder.Parameters()
        params.inferOnsets = false
        let decoder = BasicPitchNoteDecoder(parameters: params)
        let (frames, onsets) = syntheticOutput()
        let notes = decoder.framesToNotes(frames: frames, onsets: onsets)
        #expect(notes.count == 2)
        #expect(notes[0].startFrame == 10 && notes[0].endFrame == 41 && notes[0].pitch == 61)
        #expect(abs(notes[0].amplitude - 0.8) < 1e-5)
        // Found by the melodia trick (no onset).
        #expect(notes[1].pitch == 71 && notes[1].startFrame == 60 && notes[1].endFrame == 90)
    }

    @Test func withoutMelodiaOnlyOnsetNotesSurvive() {
        var params = BasicPitchNoteDecoder.Parameters()
        params.inferOnsets = false
        params.melodiaTrick = false
        let (frames, onsets) = syntheticOutput()
        let notes = BasicPitchNoteDecoder(parameters: params).framesToNotes(frames: frames, onsets: onsets)
        #expect(notes.map(\.pitch) == [61])
    }

    @Test func inferredOnsetsDetectFrameJumps() {
        var params = BasicPitchNoteDecoder.Parameters()
        params.melodiaTrick = false
        let (frames, onsets) = syntheticOutput()
        let notes = BasicPitchNoteDecoder(parameters: params).framesToNotes(frames: frames, onsets: onsets)
        #expect(Set(notes.map(\.pitch)) == [61, 71])
    }

    @Test func frequencyLimitsRemoveNotes() {
        var params = BasicPitchNoteDecoder.Parameters()
        params.maximumFrequency = PitchName.frequency(for: 66) // drops MIDI 71
        let (frames, onsets) = syntheticOutput()
        let notes = BasicPitchNoteDecoder(parameters: params).framesToNotes(frames: frames, onsets: onsets)
        #expect(notes.map(\.pitch) == [61])
    }

    @Test func inferredOnsetMatchesReferenceFormula() {
        var frames = ActivationMatrix(frames: 6, bins: 1)
        var onsets = ActivationMatrix(frames: 6, bins: 1)
        frames.values = [0, 0, 0, 0.5, 1.0, 1.0]
        onsets.values = [0, 0, 0, 0, 0.4, 0]
        // diffs: t3 = min(0.5, 0.5) = 0.5, t4 = min(0.5, 1.0) = 0.5, t5 = min(0, 0.5) = 0; max diff 0.5 → rescaled to 0.4
        let result = BasicPitchNoteDecoder.inferredOnsets(onsets: onsets, frames: frames)
        #expect(result.values == [0, 0, 0, 0.4, 0.4, 0])
    }

    @Test func pitchBendsTrackContourOffset() {
        let decoder = BasicPitchNoteDecoder()
        var contours = ActivationMatrix(frames: 10, bins: 264)
        let pitch = 60
        let center = Int((36 * log2(PitchName.frequency(for: Double(pitch)) / 27.5)).rounded())
        for t in 0..<5 { contours[t, center] = 1 }
        for t in 5..<10 { contours[t, center + 2] = 1 }
        let bends = decoder.pitchBends(contours: contours, note: .init(startFrame: 0, endFrame: 10, pitch: pitch, amplitude: 1))
        #expect(bends == [0, 0, 0, 0, 0, 2, 2, 2, 2, 2])
    }

    @Test func notesAreConvertedToSeconds() {
        let (frames, onsets) = syntheticOutput()
        let output = BasicPitchOutput(notes: frames, onsets: onsets, contours: ActivationMatrix(frames: 120, bins: 264))
        var params = BasicPitchNoteDecoder.Parameters()
        params.inferOnsets = false
        let events = BasicPitchNoteDecoder(parameters: params).notes(from: output)
        #expect(events.count == 2)
        #expect(abs(events[0].start - 10 * 256.0 / 22_050) < 1e-9)
        #expect(events[0].pitch == 61)
    }
}

// MARK: - Model integration (runs only when the Core ML model is installed)

let installedModelDirectory: URL? = {
    let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("GuitarTabTranscriber/Models/basic-pitch")
    let present = ["nmp.mlmodelc", "nmp.mlpackage"].contains { FileManager.default.fileExists(atPath: dir.appendingPathComponent($0).path) }
    return present ? dir : nil
}()

@Suite(.enabled(if: installedModelDirectory != nil, "Basic Pitch model not installed (scripts/download_models.sh)"))
struct BasicPitchModelTests {
    @Test func transcribesSynthesizedArpeggio() async throws {
        let model = try await BasicPitchTranscriber.loadModel(from: installedModelDirectory!)
        let transcriber = BasicPitchTranscriber(model: model)
        // C major arpeggio C4 E4 G4 C5, 0.5 s each, plus a ≥ 2-window-long signal to exercise stitching.
        let melody: [(pitch: Int, start: Double, duration: Double)] = [60, 64, 67, 72, 67, 64, 60].enumerated().map {
            ($0.element, 0.25 + Double($0.offset) * 0.5, 0.45)
        }
        let audio = AudioSignal(mono: SignalGenerator.render(notes: melody, sampleRate: 22_050), sampleRate: 22_050)
        let notes = try await transcriber.transcribe(audio) { _ in }

        for expected in melody {
            let match = notes.first { $0.pitch == expected.pitch && abs($0.start - expected.start) < 0.08 }
            #expect(match != nil, "missing \(expected.pitch) at \(expected.start); got \(notes.map { ($0.pitch, $0.start) })")
        }
    }
}
