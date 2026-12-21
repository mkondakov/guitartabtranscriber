import Foundation

/// Constants and windowing logic of Spotify's Basic Pitch (ICASSP 2022 model).
///
/// Port of `basic_pitch/constants.py` and the windowing helpers in `basic_pitch/inference.py`
/// (Apache-2.0, Copyright 2022 Spotify AB).
public enum BasicPitchConstants {
    public static let sampleRate = 22_050.0
    public static let fftHop = 256
    public static let windowSeconds = 2
    /// 86 (integer division, as in the reference implementation).
    public static let annotationsFPS = 22_050 / fftHop
    /// Frames the model emits per window: 172.
    public static let framesPerWindow = annotationsFPS * windowSeconds
    /// Samples the model consumes per window: 43 844.
    public static let windowSamples = 22_050 * windowSeconds - fftHop
    public static let overlappingFrames = 30
    public static let overlapSamples = overlappingFrames * fftHop
    /// Hop between windows in samples: 36 164.
    public static let hopSamples = windowSamples - overlapSamples
    public static let noteBins = 88
    public static let contourBins = 264
    public static let contourBinsPerSemitone = 3
    /// MIDI number of the first note bin (A0).
    public static let midiOffset = 21
    public static let baseFrequency = 27.5
    public static let magicAlignmentOffset = 0.0018
}

public enum BasicPitchWindowing {
    typealias C = BasicPitchConstants

    /// Splits mono 22.05 kHz audio into zero-padded model windows.
    /// Half the overlap is prepended, matching `get_audio_input`.
    public static func windows(for audio: [Float]) -> [[Float]] {
        let padded = [Float](repeating: 0, count: C.overlapSamples / 2) + audio
        var result: [[Float]] = []
        var start = 0
        while start < padded.count {
            let end = min(start + C.windowSamples, padded.count)
            var window = Array(padded[start..<end])
            if window.count < C.windowSamples {
                window.append(contentsOf: repeatElement(0, count: C.windowSamples - window.count))
            }
            result.append(window)
            start += C.hopSamples
        }
        return result
    }

    /// Stitches per-window outputs into one matrix, dropping half the overlap on each side.
    /// Port of `unwrap_output`.
    public static func unwrap(_ windows: [ActivationMatrix], originalSampleCount: Int) -> ActivationMatrix {
        guard let first = windows.first else { return ActivationMatrix(frames: 0, bins: 0, values: []) }
        let trim = C.overlappingFrames / 2
        var result = ActivationMatrix(frames: 0, bins: first.bins, values: [])
        for window in windows {
            result.appendRows(of: window.rows(trim..<(window.frames - trim)))
        }
        let framesPerWindow = C.framesPerWindow - C.overlappingFrames
        let expected = Int(Double(originalSampleCount) / Double(C.hopSamples) * Double(framesPerWindow))
        result.truncate(toFrames: expected)
        return result
    }

    /// Time in seconds of each output frame. Port of `model_frames_to_time`.
    public static func frameTimes(count: Int) -> [Double] {
        let hopSeconds = Double(C.fftHop) / C.sampleRate
        let windowOffset = hopSeconds * (Double(C.framesPerWindow) - Double(C.windowSamples) / Double(C.fftHop)) + C.magicAlignmentOffset
        return (0..<count).map { i in
            let windowNumber = Double(i / C.framesPerWindow)
            return Double(i) * hopSeconds - windowOffset * windowNumber
        }
    }
}
