import Fingering
import Foundation
import Pipeline
import TabCore
import Testing
@testable import GuitarTabTranscriber

private struct SilentLoader: AudioLoading {
    func loadAudio(from source: MediaSource, sampleRate: Double, channels: Int, progress: @escaping ProgressHandler) async throws -> AudioSignal {
        AudioSignal(channels: Array(repeating: [Float](repeating: 0, count: Int(sampleRate)), count: channels), sampleRate: sampleRate)
    }
}

private struct ScriptedTranscriber: NoteTranscribing {
    var inputSampleRate: Double { 22_050 }
    func transcribe(_ audio: AudioSignal, progress: @escaping ProgressHandler) async throws -> [NoteEvent] {
        // E minor arpeggio, quarter notes at 120 BPM.
        [40, 47, 52, 55, 59, 64].enumerated().map { NoteEvent(start: Double($0.offset) * 0.5, end: Double($0.offset) * 0.5 + 0.45, pitch: $0.element) }
    }
}

@MainActor
@Suite struct TranscriptionViewModelTests {
    func makeModel() -> TranscriptionViewModel {
        let pipeline = TranscriptionPipeline(
            fileLoader: SilentLoader(), youtubeLoader: nil, separator: nil,
            transcriber: { _ in ScriptedTranscriber() }
        )
        // Point the store at the real install so `canStart` reflects installed models; the pipeline itself is fake.
        let model = TranscriptionViewModel(models: .locate(), pipeline: pipeline)
        model.separateGuitar = false
        return model
    }

    func waitForCompletion(_ model: TranscriptionViewModel) async {
        for _ in 0..<200 where model.isRunning { try? await Task.sleep(for: .milliseconds(10)) }
    }

    @Test func runProducesTabAndRearrangesOnSettingChange() async throws {
        let model = makeModel()
        model.selectFile(URL(fileURLWithPath: "/tmp/song.wav"))
        model.arrangement.bpm = 120
        model.start()
        await waitForCompletion(model)
        #expect(model.phase == .finished)
        let tab = try #require(model.tablature)
        #expect(tab.events.count == 6)
        #expect(model.tabText.contains("e|"))

        // Changing the capo re-fingers without re-running the models.
        model.arrangement.instrument.capo = 12
        #expect(model.tablature?.instrument.capo == 12)
        #expect((model.tablature?.droppedNotes.count ?? 0) > 0) // E2 can't be played with capo 12

        #expect(model.canExport(.midi))
        #expect(!model.canExport(.guitarStem))
        let midi = try model.exportData(.midi)
        #expect(midi.prefix(4) == Data("MThd".utf8))
        #expect(model.suggestedBaseName == "song")
    }

    @Test func chordGuessingIsOptionalAndNeedsNoRerun() async throws {
        let model = makeModel()
        model.selectFile(URL(fileURLWithPath: "/tmp/song.wav"))
        model.start()
        await waitForCompletion(model)
        #expect(model.tablature?.chords.isEmpty == true)
        #expect(model.player.chords.isEmpty)

        model.arrangement.chords.isEnabled = true
        #expect(model.tablature?.chords.first?.name == "Em")
        #expect(model.player.chords.first?.voicing?.description == "022000")
        #expect(model.tabText.contains("022000"))

        model.arrangement.chords.isEnabled = false
        #expect(model.player.chords.isEmpty)
        #expect(!model.tabText.contains("022000"))
    }

    @Test func simplifyingIsOptionalAndNeedsNoRerun() async throws {
        let model = makeModel()
        model.selectFile(URL(fileURLWithPath: "/tmp/song.wav"))
        model.start()
        await waitForCompletion(model)
        let original = model.tabText
        model.arrangement.simplification.isEnabled = true
        // Nothing unusual in this riff, so nothing changes.
        #expect(model.tabText == original)
        #expect(model.tablature?.simplifiedNotes.isEmpty == true)
    }

    @Test func youtubeLinkValidation() {
        let model = makeModel()
        #expect(!model.useYouTubeLink("not a link"))
        #expect(model.source == nil)
        #expect(model.useYouTubeLink(" https://youtu.be/abcdefghijk "))
        #expect(model.source == .youtube(URL(string: "https://www.youtube.com/watch?v=abcdefghijk")!))
        #expect(model.suggestedBaseName == "abcdefghijk")
    }

    @Test func stagesHideSeparationWhenDisabled() {
        let model = makeModel()
        #expect(!model.stages.contains(.separating))
        model.separateGuitar = true
        #expect(model.stages.contains(.separating))
    }
}
