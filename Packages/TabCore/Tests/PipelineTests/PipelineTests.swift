import Foundation
import Testing
@testable import Pipeline
import Fingering
import TabCore
import YouTubeSource

/// Fakes for each stage so the orchestration can be tested without models.
struct FakeLoader: AudioLoading {
    func loadAudio(from source: MediaSource, sampleRate: Double, channels: Int, progress: @escaping ProgressHandler) async throws -> AudioSignal {
        progress(0.5)
        return AudioSignal(channels: Array(repeating: [Float](repeating: 0.1, count: Int(sampleRate * 2)), count: channels), sampleRate: sampleRate)
    }
}

final class FakeSeparator: SourceSeparating, @unchecked Sendable {
    var calls = 0
    var inputSampleRate: Double { 44_100 }
    var inputChannels: Int { 2 }
    func isolateGuitar(from audio: AudioSignal, progress: @escaping ProgressHandler) async throws -> AudioSignal {
        calls += 1
        #expect(audio.sampleRate == 44_100 && audio.channelCount == 2)
        return audio
    }
}

struct FakeTranscriber: NoteTranscribing {
    var inputSampleRate: Double { 22_050 }
    func transcribe(_ audio: AudioSignal, progress: @escaping ProgressHandler) async throws -> [NoteEvent] {
        #expect(audio.sampleRate == 22_050 && audio.channelCount == 1)
        return [40, 45, 50, 55].enumerated().map { NoteEvent(start: Double($0.offset) * 0.5, end: Double($0.offset) * 0.5 + 0.4, pitch: $0.element) }
    }
}

final class ProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [PipelineProgress] = []
    func append(_ p: PipelineProgress) { lock.lock(); items.append(p); lock.unlock() }
    var stages: [PipelineStage] { lock.lock(); defer { lock.unlock() }; return items.map(\.stage) }
}

@Suite struct PipelineTests {
    func pipeline(separator: FakeSeparator?) -> TranscriptionPipeline {
        TranscriptionPipeline(
            fileLoader: FakeLoader(),
            youtubeLoader: nil,
            separator: separator.map { s in { @Sendable _ in s } },
            transcriber: { _ in FakeTranscriber() }
        )
    }

    @Test func runsAllStagesInOrder() async throws {
        let separator = FakeSeparator()
        let log = ProgressLog()
        var options = PipelineOptions()
        options.arrangement.bpm = 120
        let result = try await pipeline(separator: separator).run(source: .file(URL(fileURLWithPath: "/x.wav")), options: options) { log.append($0) }
        #expect(separator.calls == 1)
        #expect(result.notes.count == 4)
        #expect(result.tablature.events.count == 4)
        #expect(result.tablature.allNotes.allSatisfy { $0.position.fret == 0 }) // E A D G open strings
        var seen: [PipelineStage] = []
        for s in log.stages where seen.last != s { seen.append(s) }
        #expect(seen == [.loading, .separating, .transcribing, .arranging])
        #expect(abs(result.duration - 2) < 1e-9)
    }

    @Test func skipsSeparationWhenDisabled() async throws {
        let separator = FakeSeparator()
        var options = PipelineOptions()
        options.separateGuitar = false
        let log = ProgressLog()
        let result = try await pipeline(separator: separator).run(source: .file(URL(fileURLWithPath: "/x.wav")), options: options) { log.append($0) }
        #expect(separator.calls == 0)
        #expect(!log.stages.contains(.separating))
        #expect(result.stemURL == nil)
    }

    @Test func youtubeWithoutLoaderFails() async {
        await #expect(throws: TabCoreError.self) {
            _ = try await pipeline(separator: nil).run(source: .youtube(URL(string: "https://youtu.be/abc")!), options: PipelineOptions())
        }
    }

    @Test func cancellationStopsThePipeline() async {
        let task = Task {
            try await pipeline(separator: FakeSeparator()).run(source: .file(URL(fileURLWithPath: "/x.wav")), options: PipelineOptions())
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
    }

    @Test func modelStoreReportsMissingModels() {
        let store = ModelStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        #expect(store.status == .init(basicPitch: false, demucs: false))
    }
}
