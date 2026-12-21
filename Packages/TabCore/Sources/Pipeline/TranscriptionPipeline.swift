import AudioInput
@preconcurrency import CoreML
import Fingering
import Foundation
import Separation
import TabCore
import Transcription
import YouTubeSource

public enum PipelineStage: String, CaseIterable, Sendable, Identifiable {
    case loading, separating, transcribing, arranging

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .loading: "Load audio"
        case .separating: "Isolate guitar"
        case .transcribing: "Detect notes"
        case .arranging: "Build tab"
        }
    }
}

public struct PipelineProgress: Equatable, Sendable {
    public var stage: PipelineStage
    /// Progress within the stage, 0...1.
    public var fraction: Double
}

public struct PipelineOptions: Sendable {
    public typealias NoteDetection = BasicPitchNoteDecoder.Parameters

    /// Run Demucs guitar isolation. Turn off for solo guitar recordings.
    public var separateGuitar = true
    /// Also mix Demucs' "other" stem into the guitar stem.
    public var includeOtherStem = false
    public var noteDetection = BasicPitchNoteDecoder.Parameters.guitar
    /// Remove repeats of ringing strings and overtones from the detected notes.
    public var cleanNotes = true
    public var arrangement = ArrangementSettings()
    /// Write the isolated guitar to this WAV file (optional).
    public var saveStemTo: URL?

    public init() {}
}

public struct TranscriptionResult: Sendable {
    public var source: MediaSource
    /// Local file to play back (the input file, or the downloaded YouTube audio).
    public var mediaURL: URL?
    public var duration: TimeInterval
    public var notes: [NoteEvent]
    public var tablature: Tablature
    public var stemURL: URL?
    public var stageDurations: [PipelineStage: TimeInterval]

    public init(source: MediaSource, mediaURL: URL?, duration: TimeInterval, notes: [NoteEvent], tablature: Tablature,
                stemURL: URL?, stageDurations: [PipelineStage: TimeInterval]) {
        self.source = source
        self.mediaURL = mediaURL
        self.duration = duration
        self.notes = notes
        self.tablature = tablature
        self.stemURL = stemURL
        self.stageDurations = stageDurations
    }
}

/// Orchestrates load → (separate) → transcribe → arrange. Every stage is injected, so the
/// pipeline itself is testable with fakes and models can be swapped.
public struct TranscriptionPipeline: Sendable {
    public var fileLoader: any AudioLoading
    public var youtubeLoader: (any AudioLoading)?
    /// Factories receive the run's options so they can configure (and cache) models.
    public var separator: (@Sendable (PipelineOptions) async throws -> any SourceSeparating)?
    public var transcriber: @Sendable (PipelineOptions) async throws -> any NoteTranscribing

    public init(
        fileLoader: any AudioLoading,
        youtubeLoader: (any AudioLoading)?,
        separator: (@Sendable (PipelineOptions) async throws -> any SourceSeparating)?,
        transcriber: @escaping @Sendable (PipelineOptions) async throws -> any NoteTranscribing
    ) {
        self.fileLoader = fileLoader
        self.youtubeLoader = youtubeLoader
        self.separator = separator
        self.transcriber = transcriber
    }

    /// The production wiring: AVFoundation, YouTubeKit, Demucs (MLX) and Basic Pitch (Core ML).
    public static func live(models: ModelStore) -> TranscriptionPipeline {
        let cache = ModelCache()
        return TranscriptionPipeline(
            fileLoader: MediaDecoder(),
            youtubeLoader: YouTubeAudioLoader(cacheDirectory: models.cacheDirectory.appendingPathComponent("YouTube")),
            separator: { options in
                try await cache.separator(models: models, includeOther: options.includeOtherStem)
            },
            transcriber: { options in
                BasicPitchTranscriber(model: try await cache.basicPitchModel(models: models), parameters: options.noteDetection,
                                      cleaner: options.cleanNotes ? NoteCleaner() : nil)
            }
        )
    }

    public func run(
        source: MediaSource,
        options: PipelineOptions,
        progress: @escaping @Sendable (PipelineProgress) -> Void = { _ in }
    ) async throws -> TranscriptionResult {
        var timings: [PipelineStage: TimeInterval] = [:]
        func timed<T>(_ stage: PipelineStage, _ body: () async throws -> T) async rethrows -> T {
            let start = Date()
            progress(PipelineProgress(stage: stage, fraction: 0))
            let value = try await body()
            progress(PipelineProgress(stage: stage, fraction: 1))
            timings[stage] = Date().timeIntervalSince(start)
            return value
        }

        let separator = options.separateGuitar ? try await self.separator?(options) : nil
        let transcriber = try await self.transcriber(options)

        // 1. Load at the rate the next stage wants.
        let loadRate = separator?.inputSampleRate ?? transcriber.inputSampleRate
        let loadChannels = separator?.inputChannels ?? 1
        let loader: any AudioLoading
        switch source {
        case .file: loader = fileLoader
        case .youtube:
            guard let youtubeLoader else { throw TabCoreError.unsupportedSource("YouTube support is not configured") }
            loader = youtubeLoader
        }
        let audio = try await timed(.loading) {
            try await loader.loadAudio(from: source, sampleRate: loadRate, channels: loadChannels) {
                progress(PipelineProgress(stage: .loading, fraction: $0))
            }
        }
        try Task.checkCancellation()
        let mediaURL: URL?
        switch source {
        case .file(let url): mediaURL = url
        case .youtube(let url): mediaURL = try? await (loader as? YouTubeAudioLoader)?.downloadAudio(url: url) // cached by now
        }

        // 2. Isolate guitar.
        var guitar = audio
        var stemURL: URL?
        if let separator {
            guitar = try await timed(.separating) {
                try await separator.isolateGuitar(from: audio) { progress(PipelineProgress(stage: .separating, fraction: $0)) }
            }
            if let url = options.saveStemTo {
                try WAVWriter.write(guitar, to: url)
                stemURL = url
            }
        }
        try Task.checkCancellation()

        // 3. Notes.
        let notes = try await timed(.transcribing) {
            let mono = try Resampler.resample(guitar.downmixedToMono(), to: transcriber.inputSampleRate)
            return try await transcriber.transcribe(mono) { progress(PipelineProgress(stage: .transcribing, fraction: $0)) }
        }
        try Task.checkCancellation()

        // 4. Tab.
        let tab = await timed(.arranging) { TabArranger.arrange(notes, settings: options.arrangement) }

        return TranscriptionResult(
            source: source,
            mediaURL: mediaURL,
            duration: audio.duration,
            notes: notes,
            tablature: tab,
            stemURL: stemURL,
            stageDurations: timings
        )
    }
}

/// Loads each model once and reuses it across runs.
actor ModelCache {
    private var demucs: [Bool: DemucsGuitarSeparator] = [:]
    private var basicPitch: MLModelBox?

    func separator(models: ModelStore, includeOther: Bool) throws -> DemucsGuitarSeparator {
        if let cached = demucs[includeOther] { return cached }
        let separator = try DemucsGuitarSeparator(modelsDirectory: models.directory, stems: includeOther ? ["guitar", "other"] : ["guitar"])
        demucs[includeOther] = separator
        return separator
    }

    func basicPitchModel(models: ModelStore) async throws -> MLModel {
        if let basicPitch { return basicPitch.model }
        let model = try await BasicPitchTranscriber.loadModel(from: models.basicPitchDirectory)
        basicPitch = MLModelBox(model: model)
        return model
    }
}

/// MLModel is thread-safe for predictions but not marked Sendable.
struct MLModelBox: @unchecked Sendable {
    let model: MLModel
}
