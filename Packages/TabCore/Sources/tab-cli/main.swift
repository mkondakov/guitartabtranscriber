import AudioInput
import Chords
import Fingering
import Foundation
import Pipeline
import Playback
import TabCore
import TabExport
import YouTubeSource

// Command-line front end to the same pipeline the app uses. Handy for smoke tests and batch runs.
//
//   tab-cli <file-or-youtube-url> [--no-separation] [--bpm N] [--strategy lowestPosition|minimalMovement|fixedPosition|chordShapes]
//           [--anchor N] [--tuning standard|dropD|...] [--capo N] [--models DIR] [--out DIR]

let usage = """
usage: tab-cli <audio/video file | YouTube URL> [options]
  --no-separation     skip Demucs guitar isolation (solo guitar recordings)
  --keep-all-notes    don't remove repeats of ringing strings and overtones
  --with-other        add Demucs' "other" stem to the guitar stem
  --bpm N             fixed tempo (default: estimate)
  --strategy NAME     \(FingeringStrategy.allCases.map(\.rawValue).joined(separator: " | "))
  --anchor N          box start fret for fixedPosition (default 5)
  --tuning NAME       standard | dropD | halfStepDown | dadgad | openG | sevenString | bass
  --capo N            capo fret
  --chords RATE       guess chords and write them above the tab: \(ChordChangeRate.allCases.map(\.rawValue).joined(separator: " | "))
  --simplify          leave out lone notes unrealistically far from the hand position
  --even-picking      write a steady pattern: the main note of each eighth, plus the bass
  --max-jump N        largest jump to a lone note that --simplify keeps, in frets (default 8)
  --models DIR        models directory (default: ~/Library/Application Support/GuitarTabTranscriber/Models)
  --out DIR           write tab.txt, tab.mid, tab.musicxml (and guitar.wav, synth.wav, check-mix.wav) here
  --playback-check    play original + tab synth through the audio engine for 3 s at 75% speed and report clock accuracy
"""

var arguments = Array(CommandLine.arguments.dropFirst())
guard let input = arguments.first, !input.hasPrefix("-") else {
    FileHandle.standardError.write(Data((usage + "\n").utf8))
    exit(2)
}
arguments.removeFirst()

var options = PipelineOptions()
var modelsDir: URL?
var outDir: URL?
var playbackCheck = false
let tunings: [String: Tuning] = [
    "standard": .standard, "dropD": .dropD, "halfStepDown": .halfStepDown, "dadgad": .dadgad,
    "openG": .openG, "sevenString": .sevenString, "bass": .bass,
]

@MainActor func value(_ flag: String) -> String {
    guard !arguments.isEmpty else {
        FileHandle.standardError.write(Data("missing value for \(flag)\n".utf8))
        exit(2)
    }
    return arguments.removeFirst()
}

while !arguments.isEmpty {
    let flag = arguments.removeFirst()
    switch flag {
    case "--no-separation": options.separateGuitar = false
    case "--keep-all-notes": options.cleanNotes = false
    case "--with-other": options.includeOtherStem = true
    case "--bpm": options.arrangement.bpm = Double(value(flag))
    case "--strategy":
        let name = value(flag)
        guard let strategy = FingeringStrategy(rawValue: name) else { fatalError("unknown strategy \(name)") }
        options.arrangement.strategy = strategy
    case "--anchor": options.arrangement.anchorFret = Int(value(flag)) ?? 5
    case "--tuning":
        let name = value(flag)
        guard let tuning = tunings[name] else { fatalError("unknown tuning \(name)") }
        options.arrangement.instrument.tuning = tuning
    case "--capo": options.arrangement.instrument.capo = Int(value(flag)) ?? 0
    case "--chords":
        let name = value(flag)
        guard let rate = ChordChangeRate(rawValue: name) else { fatalError("unknown chord rate \(name)") }
        options.arrangement.chords = ChordSettings(isEnabled: true, changeRate: rate)
    case "--simplify": options.arrangement.simplification.isEnabled = true
    case "--even-picking": options.arrangement.evenPicking = true
    case "--max-jump": options.arrangement.simplification.maxJump = Int(value(flag)) ?? 8
    case "--models": modelsDir = URL(fileURLWithPath: value(flag), isDirectory: true)
    case "--out": outDir = URL(fileURLWithPath: value(flag), isDirectory: true)
    case "--playback-check": playbackCheck = true
    default:
        FileHandle.standardError.write(Data("unknown option \(flag)\n\(usage)\n".utf8))
        exit(2)
    }
}

let source: MediaSource
if let url = URL(string: input), url.scheme?.hasPrefix("http") == true {
    guard YouTubeAudioLoader.isYouTubeURL(url) else { fatalError("only YouTube URLs are supported") }
    source = .youtube(url)
} else {
    source = .file(URL(fileURLWithPath: input))
}

let models = ModelStore.locate(explicit: modelsDir)
print("Models: \(models.directory.path) — Basic Pitch: \(models.status.basicPitch ? "ok" : "missing"), Demucs: \(models.status.demucs ? "ok" : "missing")")
if let outDir {
    try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
    if options.separateGuitar { options.saveStemTo = outDir.appendingPathComponent("guitar.wav") }
}

let pipeline = TranscriptionPipeline.live(models: models)
let lastPrinted = LockedValue("")
do {
    let result = try await pipeline.run(source: source, options: options) { p in
        let line = "\(p.stage.title): \(Int(p.fraction * 100))%"
        let step = "\(p.stage.rawValue)\(Int(p.fraction * 10))"
        if lastPrinted.exchange(step) != step { print(line) }
    }
    let tab = result.tablature
    print("")
    print(String(format: "Audio %.1fs, %d notes, %d tab events, tempo %.1f BPM", result.duration, result.notes.count, tab.events.count, tab.grid.bpm))
    for stage in PipelineStage.allCases {
        if let t = result.stageDurations[stage] { print(String(format: "  %@: %.2fs", stage.title, t)) }
    }
    print("")
    let text = ASCIITabRenderer().render(tab, title: source.displayName)
    print(text)
    if let outDir {
        try text.write(to: outDir.appendingPathComponent("tab.txt"), atomically: true, encoding: .utf8)
        try MIDIFileWriter().data(for: tab).write(to: outDir.appendingPathComponent("tab.mid"))
        try MusicXMLWriter().document(for: tab, title: source.displayName)
            .write(to: outDir.appendingPathComponent("tab.musicxml"), atomically: true, encoding: .utf8)
    }

    // Playback: render the tab synth and mix it against the original, exactly as the app does.
    let index = NoteTimeIndex(tablature: tab)
    let synthStart = Date()
    let synth = try TabSynthesizer.render(index, duration: result.duration, sampleRate: 44_100, gain: 1.5)
    print(String(format: "Tab synth: rendered %.1fs of audio in %.2fs", synth.duration, Date().timeIntervalSince(synthStart)))
    let original = try await MediaDecoder().decode(url: result.mediaURL!, sampleRate: 44_100, channels: 2)
    if let outDir {
        try WAVWriter.write(synth, to: outDir.appendingPathComponent("synth.wav"))
        // Offline mix with the same MixerState the app plays from: original left, synth right,
        // so the alignment can be checked by ear or in any audio editor.
        var mixer = MixerState(sampleRate: 44_100)
        mixer.setTrack(.original, PlaybackTrack(left: original.downmixedToMono().channels[0], right: [Float](repeating: 0, count: original.frameCount)))
        mixer.setTrack(.synth, PlaybackTrack(left: [Float](repeating: 0, count: synth.frameCount), right: synth.channels[0]))
        mixer.isPlaying = true
        let mixed = mixer.render(frameCount: mixer.length)
        try WAVWriter.write(AudioSignal(channels: [mixed.left, mixed.right], sampleRate: 44_100), to: outDir.appendingPathComponent("check-mix.wav"))
        print("Wrote \(outDir.path)")
    }
    if playbackCheck {
        let session = PlaybackSession()
        session.setTrack(.original, original)
        session.setTrack(.synth, synth)
        session.rate = 0.75
        session.seek(to: 1.0)
        let wallStart = Date()
        try session.play()
        try await Task.sleep(for: .seconds(3))
        let elapsedWall = Date().timeIntervalSince(wallStart)
        let position = session.mixerState.currentTime
        session.stop()
        let expected = 1.0 + elapsedWall * 0.75
        print(String(format: "Playback check: after %.2fs wall time at 75%% the read position is %.3fs (expected ≈ %.3fs, diff %+.0f ms)",
                     elapsedWall, position, expected, (position - expected) * 1000))
    }
} catch {
    FileHandle.standardError.write(Data("error: \(error.localizedDescription)\n".utf8))
    exit(1)
}

final class LockedValue: @unchecked Sendable {
    private var value: String
    private let lock = NSLock()
    init(_ value: String) { self.value = value }
    func exchange(_ new: String) -> String {
        lock.lock(); defer { lock.unlock() }
        let old = value
        value = new
        return old
    }
}
