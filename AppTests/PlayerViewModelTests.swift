import AudioInput
import Fingering
import Foundation
import Pipeline
import Playback
import TabCore
import Testing
@testable import GuitarTabTranscriber

@MainActor
@Suite(.serialized) struct PlayerViewModelTests {
    /// A 3 s WAV with three plucked notes, and a matching result.
    func makeResult() throws -> TranscriptionResult {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("player-test-\(UUID().uuidString).wav")
        let notes: [(pitch: Int, start: Double, duration: Double)] = [(52, 0.5, 0.5), (55, 1.0, 0.5), (59, 1.5, 0.5)]
        let samples = SignalGenerator.render(notes: notes, sampleRate: 44_100, tail: 1)
        try WAVWriter.write(AudioSignal(mono: samples, sampleRate: 44_100), to: url)
        let events = notes.map { NoteEvent(start: $0.start, end: $0.start + $0.duration, pitch: $0.pitch) }
        var settings = ArrangementSettings()
        settings.bpm = 120
        return TranscriptionResult(
            source: .file(url), mediaURL: url, duration: Double(samples.count) / 44_100, notes: events,
            tablature: TabArranger.arrange(events, settings: settings), stemURL: nil, stageDurations: [:]
        )
    }

    func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<300 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    @Test func loadsTracksAndBuildsTimeline() async throws {
        let player = PlayerViewModel()
        player.load(result: try makeResult())
        await waitUntil { player.isLoaded && !player.isRenderingSynth }
        #expect(player.isLoaded)
        #expect(player.availableTracks == [.original, .synth]) // no stem without separation
        #expect(player.videoPlayer == nil)
        #expect(player.noteIndex.notes.count == 3)
        #expect(abs(player.duration - 3) < 0.05)
        #expect(player.noteIndex.active(at: 1.2).map(\.pitch) == [55])
    }

    @Test func seekLoopAndPlaybackClock() async throws {
        let player = PlayerViewModel()
        player.load(result: try makeResult())
        await waitUntil { player.isLoaded && !player.isRenderingSynth }

        player.seek(to: 1.25)
        #expect(abs(player.currentTime - 1.25) < 0.001)

        player.setLoop(0.5...1.0) // outside the current position → jumps to loop start
        #expect(player.loop == 0.5...1.0)
        #expect(abs(player.currentTime - 0.5) < 0.001)
        player.setLoop(nil)

        player.rate = 0.5
        player.seek(to: 0)
        player.play()
        #expect(player.isPlaying)
        try await Task.sleep(for: .milliseconds(600))
        player.pause()
        // ~0.6 s at half speed ≈ 0.3 s of media (minus output latency and engine start-up).
        #expect(player.currentTime > 0.1 && player.currentTime < 0.4, "position \(player.currentTime)")
        #expect(!player.isPlaying)
    }

    @Test func retabbingRerendersSynth() async throws {
        let player = PlayerViewModel()
        let result = try makeResult()
        player.load(result: result)
        await waitUntil { player.isLoaded && !player.isRenderingSynth }
        var settings = ArrangementSettings()
        settings.bpm = 120
        settings.instrument.capo = 5
        player.updateTablature(TabArranger.arrange(result.notes, settings: settings))
        #expect(player.isRenderingSynth)
        await waitUntil { !player.isRenderingSynth }
        #expect(player.noteIndex.notes.allSatisfy { $0.fret >= 0 })
        #expect(player.availableTracks.contains(.synth))
    }
}
