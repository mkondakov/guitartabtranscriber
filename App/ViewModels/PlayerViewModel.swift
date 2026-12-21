import AVFoundation
import AudioInput
import Foundation
import Observation
import Pipeline
import Playback
import TabCore

/// Synchronized playback of the original recording, the isolated guitar and the synthesized tab,
/// plus an optional muted video that follows the audio clock.
///
/// The audio clock (`PlaybackSession`, a single sample-accurate read position) is the master.
/// The video is nudged back into step whenever it drifts by more than a frame or two.
@MainActor
@Observable
final class PlayerViewModel {
    nonisolated static let sampleRate = 44_100.0
    static let speeds: [Float] = [0.5, 0.6, 0.75, 0.9, 1.0]

    // MARK: Observable state
    private(set) var isLoaded = false
    private(set) var isPreparing = false
    private(set) var isRenderingSynth = false
    private(set) var isPlaying = false
    private(set) var availableTracks: Set<TrackID> = []
    private(set) var duration: TimeInterval = 0
    /// Last known position; refreshed on seek/pause and by `tick()` while playing.
    private(set) var displayTime: TimeInterval = 0
    private(set) var loop: ClosedRange<TimeInterval>?
    private(set) var noteIndex = NoteTimeIndex(notes: [])
    /// Guessed chords of the current tab (empty when chord guessing is off).
    private(set) var chords: [ChordSpan] = []
    private(set) var grid: BeatGrid?
    private(set) var stringCount = 6
    private(set) var stringLabels: [String] = Tuning.standard.stringLabels
    private(set) var videoPlayer: AVPlayer?
    private(set) var errorMessage: String?

    var followPlayhead = true
    var mixes: [TrackID: TrackMix] = [.original: TrackMix(volume: 0.8), .guitar: TrackMix(volume: 1, muted: true), .synth: TrackMix(volume: 0.7)] {
        didSet { for (id, mix) in mixes { session.setMix(mix, for: id) } }
    }
    /// General MIDI guitar used by the tab synth.
    var synthProgram: TabSynthesizer.Program = .steelGuitar {
        didSet { if synthProgram != oldValue, let tab = lastTablature { updateTablature(tab) } }
    }
    var rate: Float = 1 {
        didSet {
            session.rate = rate
            if isPlaying { videoPlayer?.rate = rate }
        }
    }

    // MARK: Internals
    @ObservationIgnored let session = PlaybackSession(sampleRate: PlayerViewModel.sampleRate)
    @ObservationIgnored private var synthTask: Task<Void, Never>?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var lastVideoCorrection = Date.distantPast
    @ObservationIgnored private var lastTablature: Tablature?

    /// Optional user SoundFont: `<models>/soundfonts/guitar.sf2` (or .dls). Falls back to macOS' built-in GM bank.
    nonisolated static func customSoundBank(models: ModelStore = .locate()) -> URL? {
        let dir = models.directory.appendingPathComponent("soundfonts", isDirectory: true)
        return ["guitar.sf2", "guitar.dls"].map { dir.appendingPathComponent($0) }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    init() {
        for (id, mix) in mixes { session.setMix(mix, for: id) }
    }

    /// Position for drawing right now (reads the audio clock directly while playing).
    var currentTime: TimeInterval { isPlaying ? session.currentTime : displayTime }

    // MARK: Loading

    func unload() {
        loadTask?.cancel()
        synthTask?.cancel()
        pause()
        for id in TrackID.allCases { session.setTrack(id, nil) }
        videoPlayer = nil
        availableTracks = []
        isLoaded = false
        noteIndex = NoteTimeIndex(notes: [])
        chords = []
        loop = nil
        session.setLoop(nil)
        displayTime = 0
        session.seek(to: 0)
        errorMessage = nil
    }

    func load(result: TranscriptionResult) {
        unload()
        isPreparing = true
        duration = result.duration
        session.setDuration(result.duration)
        let mediaURL = result.mediaURL
        let stemURL = result.stemURL
        loadTask = Task {
            async let original = Self.decode(mediaURL)
            async let stem = Self.decode(stemURL)
            async let hasVideo = Self.hasVideoTrack(mediaURL)
            let (o, s, v) = await (original, stem, hasVideo)
            guard !Task.isCancelled else { return }
            if let o { session.setTrack(.original, o); availableTracks.insert(.original) }
            if let s { session.setTrack(.guitar, s); availableTracks.insert(.guitar) }
            if v, let mediaURL {
                let player = AVPlayer(url: mediaURL)
                player.isMuted = true
                player.automaticallyWaitsToMinimizeStalling = false
                videoPlayer = player
            }
            if o == nil, mediaURL != nil { errorMessage = "Could not decode the original audio for playback." }
            // With nothing to compare against, let the user hear the guitar stem.
            if o == nil, s != nil { mixes[.guitar]?.muted = false }
            duration = session.duration
            isLoaded = true
            isPreparing = false
        }
        updateTablature(result.tablature)
    }

    /// New fingering/tuning: refresh the timeline and re-render the synth track in the background.
    func updateTablature(_ tab: Tablature) {
        lastTablature = tab
        noteIndex = NoteTimeIndex(tablature: tab)
        chords = tab.chords
        grid = tab.grid
        stringCount = tab.instrument.tuning.stringCount
        stringLabels = tab.instrument.tuning.stringLabels
        synthTask?.cancel()
        let index = noteIndex
        let length = max(duration, index.endTime)
        let program = synthProgram
        isRenderingSynth = true
        synthTask = Task {
            try? await Task.sleep(for: .milliseconds(150)) // debounce rapid setting changes
            guard !Task.isCancelled else { return }
            let rendered = await Task.detached(priority: .userInitiated) {
                Result {
                    try TabSynthesizer.render(index, duration: length, sampleRate: PlayerViewModel.sampleRate, program: program,
                                              soundBank: PlayerViewModel.customSoundBank(), gain: 1.5)
                }
            }.value
            guard !Task.isCancelled else { return }
            switch rendered {
            case .success(let audio):
                session.setTrack(.synth, audio)
                availableTracks.insert(.synth)
            case .failure(let error):
                errorMessage = "Tab synth unavailable: \(error.localizedDescription)"
            }
            isRenderingSynth = false
        }
    }

    nonisolated private static func decode(_ url: URL?) async -> AudioSignal? {
        guard let url else { return nil }
        return try? await MediaDecoder().decode(url: url, sampleRate: sampleRate, channels: 2)
    }

    nonisolated private static func hasVideoTrack(_ url: URL?) async -> Bool {
        guard let url else { return false }
        return ((try? await AVURLAsset(url: url).loadTracks(withMediaType: .video)) ?? []).isEmpty == false
    }

    // MARK: Transport

    func togglePlay() { isPlaying ? pause() : play() }

    func play() {
        guard isLoaded || availableTracks.contains(.synth) else { return }
        do {
            try session.play()
            isPlaying = true
            syncVideo(force: true)
            videoPlayer?.rate = rate
        } catch {
            errorMessage = "Audio output failed: \(error.localizedDescription)"
        }
    }

    func pause() {
        session.pause()
        isPlaying = false
        displayTime = session.currentTime
        videoPlayer?.pause()
        syncVideo(force: true)
    }

    func seek(to time: TimeInterval) {
        session.seek(to: time)
        displayTime = session.mixerState.currentTime
        syncVideo(force: true)
    }

    func skip(by seconds: TimeInterval) { seek(to: max(0, min(duration, currentTime + seconds))) }

    func setLoop(_ region: ClosedRange<TimeInterval>?) {
        session.setLoop(region)
        loop = session.loop
        if let loop, !(loop.contains(currentTime)) { seek(to: loop.lowerBound) }
    }

    /// Called every display frame while playing (from the timeline's TimelineView).
    func tick() {
        guard isPlaying else { return }
        if !session.isPlaying { // reached the end
            isPlaying = false
            videoPlayer?.pause()
        }
        displayTime = session.currentTime
        syncVideo(force: false)
    }

    private func syncVideo(force: Bool) {
        guard let video = videoPlayer else { return }
        let target = session.currentTime
        let drift = abs(video.currentTime().seconds - target)
        guard force || (drift > 0.08 && Date().timeIntervalSince(lastVideoCorrection) > 0.5) else { return }
        lastVideoCorrection = Date()
        video.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }
}
