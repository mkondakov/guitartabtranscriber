import Accelerate
import DemucsMLX
import Foundation
import TabCore

/// Isolates the guitar stem with HT-Demucs 6-stem (drums, bass, other, vocals, guitar, piano)
/// running on the GPU via MLX.
public final class DemucsGuitarSeparator: SourceSeparating, @unchecked Sendable {
    public static let modelName = "htdemucs_6s"

    /// Which stem(s) to return. "guitar" alone is the default; adding "other" helps when
    /// the model mislabels clean or synth-like guitar parts.
    public var stems: [String]
    private let separator: DemucsSeparator

    public var inputSampleRate: Double { Double(separator.sampleRate) }
    public var inputChannels: Int { separator.audioChannels }

    /// - Parameter modelsDirectory: folder containing `htdemucs_6s/htdemucs_6s.safetensors` + config.
    public init(modelsDirectory: URL, stems: [String] = ["guitar"], shifts: Int = 1) throws {
        let dir = modelsDirectory.appendingPathComponent(Self.modelName, isDirectory: true)
        guard FileManager.default.fileExists(atPath: dir.appendingPathComponent("\(Self.modelName).safetensors").path) else {
            throw TabCoreError.modelNotFound("\(Self.modelName) in \(modelsDirectory.path)")
        }
        self.stems = stems
        self.separator = try DemucsSeparator(
            modelName: Self.modelName,
            parameters: DemucsSeparationParameters(shifts: shifts, overlap: 0.25, split: true, segmentSeconds: nil, batchSize: 1, seed: 0),
            modelDirectory: dir
        )
    }

    public static func isInstalled(in modelsDirectory: URL) -> Bool {
        FileManager.default.fileExists(atPath: modelsDirectory
            .appendingPathComponent(modelName).appendingPathComponent("\(modelName).safetensors").path)
    }

    public func isolateGuitar(from audio: AudioSignal, progress: @escaping ProgressHandler) async throws -> AudioSignal {
        let prepared = audio.withChannelCount(inputChannels)
        guard abs(prepared.sampleRate - inputSampleRate) < 0.5 else {
            throw TabCoreError.inference("Demucs expects \(inputSampleRate) Hz, got \(prepared.sampleRate)")
        }
        let demucsAudio = try DemucsAudio(channelMajor: prepared.channels.flatMap { $0 }, channels: prepared.channelCount, sampleRate: Int(prepared.sampleRate))
        let token = DemucsCancelToken()
        let separator = self.separator
        let wanted = stems

        let result: DemucsSeparationResult = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                separator.separate(
                    audio: demucsAudio,
                    cancelToken: token,
                    progress: { p in progress(Double(p.fraction)) },
                    completion: { continuation.resume(with: $0) }
                )
            }
        } onCancel: {
            token.cancel()
        }
        try Task.checkCancellation()

        let selected = wanted.compactMap { result.stems[$0] }
        guard let first = selected.first else {
            throw TabCoreError.inference("Demucs produced no \(wanted.joined(separator: "/")) stem (got \(result.stems.keys.sorted()))")
        }
        let frames = first.frameCount
        var channels = Array(repeating: [Float](repeating: 0, count: frames), count: first.channels)
        for stem in selected {
            for c in 0..<stem.channels {
                let base = c * stem.frameCount
                let samples = stem.channelMajorSamples[base..<(base + min(frames, stem.frameCount))]
                if samples.count == frames { channels[c] = vDSP.add(channels[c], samples) }
            }
        }
        return AudioSignal(channels: channels, sampleRate: Double(first.sampleRate))
    }
}
