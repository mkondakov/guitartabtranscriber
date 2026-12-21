import Foundation

/// Reports fractional progress (0...1) of a single stage. May be called from any thread.
public typealias ProgressHandler = @Sendable (Double) -> Void

/// Where the audio comes from.
public enum MediaSource: Hashable, Sendable, Codable {
    /// A local audio or video file.
    case file(URL)
    /// A YouTube watch / share URL.
    case youtube(URL)

    public var displayName: String {
        switch self {
        case .file(let url): url.lastPathComponent
        case .youtube(let url): url.absoluteString
        }
    }
}

// Each pipeline stage sits behind a protocol so models can be swapped (or faked in tests).

/// Turns a media source into PCM at the requested rate/channel count.
public protocol AudioLoading: Sendable {
    func loadAudio(from source: MediaSource, sampleRate: Double, channels: Int, progress: @escaping ProgressHandler) async throws -> AudioSignal
}

/// Isolates the guitar from a full mix.
public protocol SourceSeparating: Sendable {
    /// Sample rate the separator expects its input at.
    var inputSampleRate: Double { get }
    var inputChannels: Int { get }
    func isolateGuitar(from audio: AudioSignal, progress: @escaping ProgressHandler) async throws -> AudioSignal
}

/// Polyphonic pitch tracker producing note events.
public protocol NoteTranscribing: Sendable {
    var inputSampleRate: Double { get }
    func transcribe(_ audio: AudioSignal, progress: @escaping ProgressHandler) async throws -> [NoteEvent]
}

public enum TabCoreError: LocalizedError, Equatable {
    case modelNotFound(String)
    case unsupportedSource(String)
    case decodingFailed(String)
    case emptyAudio
    case inference(String)

    public var errorDescription: String? {
        switch self {
        case .modelNotFound(let detail): "Model not found: \(detail). Run scripts/download_models.sh."
        case .unsupportedSource(let detail): "Unsupported source: \(detail)"
        case .decodingFailed(let detail): "Could not decode audio: \(detail)"
        case .emptyAudio: "The audio is empty."
        case .inference(let detail): "Model inference failed: \(detail)"
        }
    }
}
