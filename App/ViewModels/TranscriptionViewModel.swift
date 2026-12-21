import Fingering
import Foundation
import Observation
import Pipeline
import TabCore
import TabExport
import UniformTypeIdentifiers
import YouTubeSource

/// Drives the whole UI: input selection, pipeline execution with per-stage progress,
/// re-arranging the tab when fingering settings change, and exports.
@MainActor
@Observable
final class TranscriptionViewModel {
    enum Phase: Equatable {
        case idle
        case running
        case finished
        case failed(String)
    }

    // MARK: Input
    var source: MediaSource?
    var youtubeText = ""

    // MARK: Options
    var separateGuitar = true
    var includeOtherStem = false
    var noteDetection = BasicPitchNoteDecoderParameters.guitar
    /// Remove repeats of ringing strings and overtones. Applies on the next run.
    var cleanNotes = true
    /// Editing these re-arranges the existing notes immediately (no model re-run).
    var arrangement = ArrangementSettings() {
        didSet { if arrangement != oldValue { rearrange() } }
    }

    // MARK: State
    private(set) var phase: Phase = .idle
    private(set) var currentStage: PipelineStage?
    private(set) var stageProgress: [PipelineStage: Double] = [:]
    private(set) var result: TranscriptionResult?
    private(set) var tablature: Tablature?
    private(set) var tabText = ""
    private(set) var modelStatus: ModelStore.Status

    let models: ModelStore
    /// Synced playback of the current result.
    let player = PlayerViewModel()
    private let pipeline: TranscriptionPipeline
    private var task: Task<Void, Never>?

    init(models: ModelStore = .locate(), pipeline: TranscriptionPipeline? = nil) {
        self.models = models
        self.pipeline = pipeline ?? .live(models: models)
        self.modelStatus = models.status
    }

    var isRunning: Bool { phase == .running }

    var canStart: Bool {
        !isRunning && source != nil && modelStatus.basicPitch && (!separateGuitar || modelStatus.demucs)
    }

    var stages: [PipelineStage] {
        PipelineStage.allCases.filter { $0 != .separating || separateGuitar }
    }

    // MARK: Input handling

    func selectFile(_ url: URL) {
        source = .file(url)
        youtubeText = ""
    }

    /// Returns false if the text is not a YouTube URL.
    @discardableResult
    func useYouTubeLink(_ text: String) -> Bool {
        guard let url = YouTubeAudioLoader.canonicalURL(from: text) else { return false }
        source = .youtube(url)
        return true
    }

    func refreshModelStatus() {
        modelStatus = models.status
    }

    // MARK: Running

    func start() {
        guard let source, !isRunning else { return }
        task?.cancel()
        phase = .running
        result = nil
        tablature = nil
        tabText = ""
        stageProgress = [:]
        currentStage = nil
        player.unload()

        var options = PipelineOptions()
        options.separateGuitar = separateGuitar
        options.includeOtherStem = includeOtherStem
        options.noteDetection = noteDetection
        options.cleanNotes = cleanNotes
        options.arrangement = arrangement
        if separateGuitar {
            options.saveStemTo = FileManager.default.temporaryDirectory
                .appendingPathComponent("GuitarTabTranscriber-\(UUID().uuidString)-guitar.wav")
        }

        let pipeline = self.pipeline
        // The task keeps the view model alive while it runs; `cancel()` ends it early.
        task = Task {
            do {
                let result = try await pipeline.run(source: source, options: options) { progress in
                    Task { @MainActor in self.apply(progress) }
                }
                finish(with: result)
            } catch is CancellationError {
                phase = .idle
            } catch {
                phase = Task.isCancelled ? .idle : .failed(error.localizedDescription)
            }
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        phase = .idle
        currentStage = nil
    }

    private func apply(_ progress: PipelineProgress) {
        guard isRunning else { return }
        currentStage = progress.stage
        stageProgress[progress.stage] = max(stageProgress[progress.stage] ?? 0, progress.fraction)
    }

    private func finish(with result: TranscriptionResult) {
        self.result = result
        for stage in stages { stageProgress[stage] = 1 }
        currentStage = nil
        phase = .finished
        show(result.tablature)
        player.load(result: result)
    }

    /// Re-runs only the fingering/quantization step on the cached notes.
    func rearrange() {
        guard let notes = result?.notes else { return }
        let tab = TabArranger.arrange(notes, settings: arrangement)
        show(tab)
        player.updateTablature(tab)
    }

    private func show(_ tab: Tablature) {
        tablature = tab
        tabText = ASCIITabRenderer(measuresPerLine: 4).render(tab, title: source?.displayName)
    }

    // MARK: Export

    enum ExportKind: String, CaseIterable, Identifiable {
        case asciiTab, midi, musicXML, guitarStem
        var id: String { rawValue }
        var title: String {
            switch self {
            case .asciiTab: "ASCII Tab (.txt)"
            case .midi: "MIDI (.mid)"
            case .musicXML: "MusicXML (.musicxml)"
            case .guitarStem: "Isolated guitar (.wav)"
            }
        }
        var contentType: UTType {
            switch self {
            case .asciiTab: .plainText
            case .midi: .midi
            case .musicXML: UTType(filenameExtension: "musicxml", conformingTo: .xml) ?? .xml
            case .guitarStem: .wav
            }
        }
    }

    func canExport(_ kind: ExportKind) -> Bool {
        switch kind {
        case .guitarStem: result?.stemURL != nil
        default: tablature != nil
        }
    }

    func exportData(_ kind: ExportKind) throws -> Data {
        guard let tab = tablature else { throw CocoaError(.fileNoSuchFile) }
        switch kind {
        case .asciiTab: return Data(tabText.utf8)
        case .midi: return MIDIFileWriter().data(for: tab)
        case .musicXML: return Data(MusicXMLWriter().document(for: tab, title: suggestedBaseName).utf8)
        case .guitarStem:
            guard let url = result?.stemURL else { throw CocoaError(.fileNoSuchFile) }
            return try Data(contentsOf: url)
        }
    }

    var suggestedBaseName: String {
        switch source {
        case .file(let url): url.deletingPathExtension().lastPathComponent
        case .youtube(let url): YouTubeAudioLoader.videoID(from: url) ?? "youtube"
        case nil: "Transcription"
        }
    }
}

/// Short alias so views don't need to import Transcription.
typealias BasicPitchNoteDecoderParameters = PipelineOptions.NoteDetection
