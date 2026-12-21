import AudioInput
import Foundation
import os
import TabCore
import YouTubeKit

/// Fetches the best audio-only stream of a YouTube video and decodes it.
///
/// Extraction runs locally (`methods: [.local]`); YouTubeKit's optional remote-server
/// fallback is deliberately not used. Downloaded audio is cached in `cacheDirectory`
/// so re-running a transcription works offline.
public struct YouTubeAudioLoader: AudioLoading {
    public var cacheDirectory: URL
    private let decoder = MediaDecoder()
    private static let log = Logger(subsystem: "com.guitartabtranscriber", category: "YouTube")

    public init(cacheDirectory: URL) {
        self.cacheDirectory = cacheDirectory
    }

    /// Extracts the video ID from watch, share (youtu.be), shorts, live, embed and YouTube Music URLs.
    /// Everything else in the URL (playlist, radio, timestamp) is ignored.
    public static func videoID(from url: URL) -> String? {
        let host = url.host?.lowercased() ?? ""
        let parts = url.pathComponents.filter { $0 != "/" }
        func matches(_ domain: String) -> Bool { host == domain || host.hasSuffix("." + domain) }
        let candidate: String?
        if matches("youtu.be") {
            candidate = parts.first
        } else if matches("youtube.com") || matches("youtube-nocookie.com") {
            if parts.count >= 2, ["shorts", "embed", "live", "v"].contains(parts[0]) {
                candidate = parts[1]
            } else {
                candidate = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "v" }?.value
            }
        } else {
            candidate = nil
        }
        guard let id = candidate, id.wholeMatch(of: /[A-Za-z0-9_-]{11}/) != nil else { return nil }
        return id
    }

    /// Turns pasted text (with or without `https://`) into a plain watch URL without playlist parameters.
    public static func canonicalURL(from text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let full = trimmed.contains("://") ? trimmed : "https://" + trimmed
        guard let url = URL(string: full), let id = videoID(from: url) else { return nil }
        return URL(string: "https://www.youtube.com/watch?v=\(id)")
    }

    public static func isYouTubeURL(_ url: URL) -> Bool { videoID(from: url) != nil }

    public func loadAudio(from source: MediaSource, sampleRate: Double, channels: Int, progress: @escaping ProgressHandler) async throws -> AudioSignal {
        guard case .youtube(let url) = source else {
            return try await decoder.loadAudio(from: source, sampleRate: sampleRate, channels: channels, progress: progress)
        }
        let file = try await downloadAudio(url: url, progress: { progress($0 * 0.8) })
        return try await decoder.decode(url: file, sampleRate: sampleRate, channels: channels) { progress(0.8 + $0 * 0.2) }
    }

    /// Downloads (or reuses the cached copy of) the audio stream and returns the local file URL.
    public func downloadAudio(url: URL, progress: @escaping ProgressHandler = { _ in }) async throws -> URL {
        guard let id = Self.videoID(from: url) else {
            throw TabCoreError.unsupportedSource("not a YouTube URL: \(url.absoluteString)")
        }
        try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        if let cached = try? FileManager.default.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: nil)
            .first(where: { $0.deletingPathExtension().lastPathComponent == id }) {
            progress(1)
            return cached
        }

        let destination = cacheDirectory.appendingPathComponent(id).appendingPathExtension("m4a")
        do {
            try await fetchAudio(id: id, to: destination, progress: progress)
        } catch let error as RangedDownloader.HTTPError where error.status == 403 || error.status == 410 {
            // Stream links are short-lived and sometimes rejected; one fresh extraction usually fixes it.
            Self.log.notice("HTTP \(error.status) for \(id, privacy: .public), extracting again")
            do {
                try await fetchAudio(id: id, to: destination, progress: progress)
            } catch let error as RangedDownloader.HTTPError {
                throw Self.refused(error)
            }
        } catch let error as RangedDownloader.HTTPError {
            throw Self.refused(error)
        }
        progress(1)
        return destination
    }

    private static func refused(_ error: RangedDownloader.HTTPError) -> TabCoreError {
        .unsupportedSource("YouTube refused the audio download (HTTP \(error.status)). Try again later, or use a local file.")
    }

    private func fetchAudio(id: String, to destination: URL, progress: @escaping ProgressHandler) async throws {
        let started = Date()
        let streams: [YouTubeKit.Stream]
        do {
            streams = try await YouTube(videoID: id, methods: [.local]).streams
        } catch {
            try Task.checkCancellation()
            Self.log.error("extraction failed for \(id, privacy: .public): \(String(describing: error), privacy: .public)")
            throw TabCoreError.unsupportedSource(
                "couldn't read this YouTube video (\(error.localizedDescription)). It may be private, age- or region-restricted, or YouTube may have changed.")
        }
        let audioOnly = streams.filterAudioOnly()
        // Prefer AAC in MP4 (m4a): AVFoundation decodes it natively; WebM/Opus is not supported.
        guard let stream = audioOnly.filter({ $0.fileExtension == .m4a }).highestAudioBitrateStream()
            ?? audioOnly.filter({ $0.isNativelyPlayable }).highestAudioBitrateStream()
        else {
            throw TabCoreError.unsupportedSource("this YouTube video has no audio format macOS can decode")
        }
        progress(0.05)
        try await stream.waitUntilAvailable()
        let extracted = Date()
        try await RangedDownloader().download(stream.url, to: destination) { progress(0.05 + $0 * 0.95) }
        Self.log.info("\(id, privacy: .public): YouTubeKit extraction \(extracted.timeIntervalSince(started))s, download \(Date().timeIntervalSince(extracted))s")
    }
}
