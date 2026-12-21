import AudioInput
import Foundation
import Pipeline
import TabCore
import Testing

/// Runs the real Demucs model on the GPU. The scheme turns on Metal API validation for tests,
/// which aborts the process if a GPU object is freed while still in use.
@Suite(.serialized, .enabled(if: ModelStore.locate().status.demucs && ModelStore.locate().status.basicPitch, "models not installed"))
struct SeparationGPUTests {
    /// Long enough for several Demucs segments.
    private func makeSong() throws -> URL {
        let rate = 44_100.0
        let samples = (0..<Int(rate * 25)).map { i -> Float in
            let t = Double(i) / rate
            let pitch = [110.0, 146.8, 196.0, 246.9][Int(t * 2) % 4]
            let decay = exp(-3 * (t * 2).truncatingRemainder(dividingBy: 1))
            return Float(0.4 * decay * sin(2 * Double.pi * pitch * t))
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("gpu-\(UUID().uuidString).wav")
        try WAVWriter.write(AudioSignal(channels: [samples, samples], sampleRate: rate), to: url)
        return url
    }

    @Test func validationIsOn() {
        #expect(ProcessInfo.processInfo.environment["MTL_DEBUG_LAYER"] == "1")
    }

    @Test(.timeLimit(.minutes(3))) func survivesCancelAndRestartUnderMetalValidation() async throws {
        let song = try makeSong()
        defer { try? FileManager.default.removeItem(at: song) }
        let pipeline = TranscriptionPipeline.live(models: .locate())
        var options = PipelineOptions()
        options.separateGuitar = true

        // Cancel once separation is under way.
        let (separating, signal) = AsyncStream.makeStream(of: Void.self)
        let first = Task { [options] in
            try await pipeline.run(source: .file(song), options: options) { p in
                if p.stage == .separating, p.fraction > 0.05, p.fraction < 1 { signal.yield() }
            }
        }
        for await _ in separating { break }
        first.cancel()

        // Restart at once, with other stems so a second model loads while the first run winds down.
        options.includeOtherStem = true
        let result = try await pipeline.run(source: .file(song), options: options)
        #expect(abs(result.duration - 25) < 0.1)
        await #expect(throws: (any Error).self) { try await first.value }
    }
}
