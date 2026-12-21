import CoreML
import Foundation
import TabCore

/// Runs Spotify's Basic Pitch Core ML model (`nmp.mlpackage`) over mono 22.05 kHz audio.
public final class BasicPitchTranscriber: NoteTranscribing, @unchecked Sendable {
    // MLModel prediction is thread-safe; the class is immutable after init.
    private let model: MLModel
    public let decoder: BasicPitchNoteDecoder
    /// Checks the detected notes against the audio; nil keeps them all.
    public let cleaner: NoteCleaner?

    public var inputSampleRate: Double { BasicPitchConstants.sampleRate }

    public init(model: MLModel, parameters: BasicPitchNoteDecoder.Parameters = .guitar, cleaner: NoteCleaner? = NoteCleaner()) {
        self.model = model
        var parameters = parameters
        // The melodia trick adds notes without an onset; on ringing strings those are mostly false.
        if cleaner != nil { parameters.melodiaTrick = false }
        self.decoder = BasicPitchNoteDecoder(parameters: parameters)
        self.cleaner = cleaner
    }

    /// Loads `nmp.mlmodelc` from `directory`, compiling `nmp.mlpackage` there first if needed.
    public static func loadModel(from directory: URL, computeUnits: MLComputeUnits = .cpuOnly) async throws -> MLModel {
        let fm = FileManager.default
        let compiled = directory.appendingPathComponent("nmp.mlmodelc")
        let package = directory.appendingPathComponent("nmp.mlpackage")
        if !fm.fileExists(atPath: compiled.path) {
            guard fm.fileExists(atPath: package.path) else {
                throw TabCoreError.modelNotFound("Basic Pitch (nmp.mlpackage) in \(directory.path)")
            }
            let temp = try await MLModel.compileModel(at: package)
            try? fm.removeItem(at: compiled)
            try fm.copyItem(at: temp, to: compiled)
        }
        let configuration = MLModelConfiguration()
        // CPU matches the reference implementation's numerics; the model is tiny anyway.
        configuration.computeUnits = computeUnits
        return try MLModel(contentsOf: compiled, configuration: configuration)
    }

    public func transcribe(_ audio: AudioSignal, progress: @escaping ProgressHandler) async throws -> [NoteEvent] {
        let output = try await predict(audio, progress: progress)
        let notes = decoder.notes(from: output)
        guard let cleaner else { return notes }
        return cleaner.clean(notes, audio: audio.downmixedToMono().channels[0], sampleRate: audio.sampleRate)
    }

    /// Raw network output for the whole signal (stitched windows).
    public func predict(_ audio: AudioSignal, progress: @escaping ProgressHandler = { _ in }) async throws -> BasicPitchOutput {
        guard abs(audio.sampleRate - inputSampleRate) < 0.5 else {
            throw TabCoreError.inference("Basic Pitch expects \(inputSampleRate) Hz, got \(audio.sampleRate)")
        }
        let mono = audio.downmixedToMono().channels[0]
        guard !mono.isEmpty else { throw TabCoreError.emptyAudio }

        let windows = BasicPitchWindowing.windows(for: mono)
        var notes: [ActivationMatrix] = []
        var onsets: [ActivationMatrix] = []
        var contours: [ActivationMatrix] = []
        let input = try MLMultiArray(shape: [1, NSNumber(value: BasicPitchConstants.windowSamples), 1], dataType: .float32)

        for (index, window) in windows.enumerated() {
            try Task.checkCancellation()
            let pointer = input.dataPointer.bindMemory(to: Float.self, capacity: window.count)
            window.withUnsafeBufferPointer { pointer.update(from: $0.baseAddress!, count: window.count) }
            let features = try MLDictionaryFeatureProvider(dictionary: ["input_2": MLFeatureValue(multiArray: input)])
            let result = try await model.prediction(from: features)
            notes.append(try Self.matrix(result, "Identity_1"))
            onsets.append(try Self.matrix(result, "Identity_2"))
            contours.append(try Self.matrix(result, "Identity"))
            progress(Double(index + 1) / Double(windows.count))
        }

        return BasicPitchOutput(
            notes: BasicPitchWindowing.unwrap(notes, originalSampleCount: mono.count),
            onsets: BasicPitchWindowing.unwrap(onsets, originalSampleCount: mono.count),
            contours: BasicPitchWindowing.unwrap(contours, originalSampleCount: mono.count)
        )
    }

    /// Copies a [1, frames, bins] multi-array into an ActivationMatrix, honouring strides and dtype.
    static func matrix(_ provider: MLFeatureProvider, _ name: String) throws -> ActivationMatrix {
        guard let array = provider.featureValue(for: name)?.multiArrayValue, array.shape.count == 3 else {
            throw TabCoreError.inference("missing output \(name)")
        }
        let frames = array.shape[1].intValue
        let bins = array.shape[2].intValue
        let s1 = array.strides[1].intValue
        let s2 = array.strides[2].intValue
        var values = [Float](repeating: 0, count: frames * bins)
        switch array.dataType {
        case .float32:
            let p = array.dataPointer.bindMemory(to: Float.self, capacity: array.count)
            for t in 0..<frames { for f in 0..<bins { values[t * bins + f] = p[t * s1 + f * s2] } }
        case .float16:
            let p = array.dataPointer.bindMemory(to: Float16.self, capacity: array.count)
            for t in 0..<frames { for f in 0..<bins { values[t * bins + f] = Float(p[t * s1 + f * s2]) } }
        default:
            for t in 0..<frames { for f in 0..<bins { values[t * bins + f] = array[[0, t, f] as [NSNumber]].floatValue } }
        }
        return ActivationMatrix(frames: frames, bins: bins, values: values)
    }
}
