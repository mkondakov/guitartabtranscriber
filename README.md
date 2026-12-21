# Guitar Tab Transcriber

<img src="docs/icon.png" width="128" alt="App icon">

A native macOS app (SwiftUI) that turns a song into guitar tablature, fully offline:

```
audio / video file ─┐
                    ├─► decode (AVFoundation) ─► isolate guitar (HT-Demucs 6s, MLX) ─► notes (Basic Pitch, Core ML) ─► fingering (Viterbi) ─► tab / MIDI / MusicXML
YouTube link ───────┘   (YouTubeKit, local extraction)
```

No Python, no subscriptions, no cloud. After the models are downloaded once, everything except YouTube fetching works without a network.

## Quick start

```bash
scripts/download_models.sh          # ~110 MB, into ~/Library/Application Support/GuitarTabTranscriber/Models
xcodegen generate                   # creates GuitarTabTranscriber.xcodeproj from project.yml
open GuitarTabTranscriber.xcodeproj # build & run the GuitarTabTranscriber scheme
```

Requirements: Apple Silicon Mac, macOS 15+, Xcode 16+ (tested with Xcode 27.2), [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

### Chord guessing (optional)

Turn on **Guess chords** in the settings (CLI: `--chords perBar|perHalfBar|perBeat`) for songs built around chords. Each chord and its shape go above the tab, lowest string first, `x` = not played:

```
    Am
  x02210
```

The shape is the one the tab plays under that chord, so jazz voicings and alterations show up as they are (`Dm7 xx0565`, `Cadd9`, `D/F#`), and a chord that moves up the neck gets a new label. When only one or two strings are played, a common shape is shown if it contains them, otherwise just the name. Names are relative to the capo, like the fret numbers; MIDI markers and MusicXML chord symbols use the sounding chord without added alterations. It works from the detected notes, so check the result by ear. The bar lines come from a single estimated tempo.

### Even picking pattern (optional)

For fingerstyle songs (CLI: `--even-picking`): writes a steady pattern in eighth notes with one main note at a time, plus the bass on beats 1 and 3. Easier to read; fast runs are thinned out.

### Simplify / normalize tab (optional)

Leaves out lone notes far from where the hand is, such as a 17 between open chords; these are usually overtones the pitch tracker mistook for notes. Quick trips up the neck and back (one 16th note at a normal tempo) are first re-fingered where the hand already is, and only notes with no reachable position are left out. Chords and licks up the neck are kept. **Largest jump** (default 8 frets) sets how strict it is, and turning the option off brings every note back. CLI: `--simplify`, `--max-jump N`.

The app icon is drawn in code: edit `scripts/make_icon.swift`, then run `swift scripts/make_icon.swift`.

Command-line version of the same pipeline (useful for batch runs and debugging):

```bash
cd Packages/TabCore
xcodebuild -scheme tab-cli -destination 'platform=macOS' -configuration Release -derivedDataPath ../../build/CLI build
../../build/CLI/Build/Products/Release/tab-cli song.mp3 --out out/ --strategy minimalMovement
```

Build `tab-cli` with `xcodebuild`, not `swift build`: only Xcode compiles MLX's Metal shaders (`default.metallib`), which Demucs needs at runtime.

## Playback and practice

After a transcription, the detail pane shows a player and the tab on a **scrolling timeline**. The x axis is real time in the recording, so the tab stays aligned with the audio even when the tempo estimate is off. Faint beat and bar lines from the tempo grid are drawn on top.

![Timeline](docs/screenshots/timeline.png)

- **Play / pause / seek:** space, ←/→ (±5 s), or the scrubber. With **Follow playhead** on, the timeline scrolls with playback; scrolling it yourself turns following off.
- **Highlighting:** notes that are sounding right now are highlighted.
- **Click a note** to jump to it. **Drag across the timeline** to loop that A–B region; clear it with the ✕ button next to the loop times.
- **Speed:** 50–100%, without changing pitch.
- **Mixer** (slider icon): volume and mute for the original, the isolated guitar stem and the tab synth, plus the synth's guitar sound. Play the original together with the synth to hear where the tab is wrong.
- **Video files** play muted above the transport, following the audio clock.
- **Text tab:** the ASCII view is still there under the "Text tab" switch.

How sync works: the three audio tracks (original at 44.1 kHz, Demucs guitar stem, tab synth) are mixed inside a single `AVAudioSourceNode` from one shared, sample-accurate read position (`MixerState`). They can't drift apart, and loops wrap on the exact sample. `AVAudioUnitTimePitch` then changes the speed. That read position is the master clock for the playhead and for the video, which is re-seeked when it drifts more than 80 ms.

The tab synth renders the tab offline with Apple's AUSampler, faster than real time (6 s of tab renders in about 0.03 s), so it's just another sample-locked track. It re-renders in the background whenever the fingering, tuning or capo changes. The sound comes from the General MIDI bank that ships with macOS (`gs_instruments.dls`), so there's nothing to download or license. To use your own SoundFont, put it at `<models dir>/soundfonts/guitar.sf2`.

## Architecture

The app target is a thin SwiftUI/MVVM layer. Everything else lives in the local Swift package `Packages/TabCore`, split into modules. Each pipeline stage sits behind a protocol in `TabCore`, so you can swap models or use fakes in tests.

| Module | Responsibility | Depends on |
|---|---|---|
| `TabCore` | Core types (`AudioSignal`, `NoteEvent`, `Tuning`/`Instrument`, `Tablature`), beat grid, tempo estimation, chord grouping, stage protocols (`AudioLoading`, `SourceSeparating`, `NoteTranscribing`) | – |
| `AudioInput` | `MediaDecoder`: any AVFoundation file (wav/mp3/m4a/flac/aiff/mp4/mov…) → Float PCM at the requested rate/channels; `Resampler` (AVAudioConverter); `WAVWriter` | AVFoundation |
| `Chords` | `ChordDetector` (dynamic programming over beats: chord tones, bass, cost per change), `VoicingLibrary` (open and barre shapes, search for other tunings), `ChordAnnotator` | – |
| `YouTubeSource` | `YouTubeAudioLoader`: best audio-only m4a stream, local extraction only (YouTubeKit's remote fallback is off), cached per video ID | YouTubeKit |
| `Separation` | `DemucsGuitarSeparator`: HT-Demucs 6-stem → `guitar` stem (optionally + `other`), cancellable, with progress | DemucsMLX (vendored) → mlx-swift |
| `DemucsMLX` | Vendored copy of [demucs-mlx-swift](https://github.com/kylehowells/demucs-mlx-swift) (MIT), with the Hugging Face download code removed so it needs only mlx-swift. See `Sources/DemucsMLX/VENDORED.md` | mlx-swift |
| `Transcription` | `BasicPitchTranscriber` (Core ML runner, 2 s windows with overlap) + `BasicPitchNoteDecoder`, a faithful Swift port of Basic Pitch's note post-processing (onset peaks, inferred onsets, melodia trick, pitch bends), then `NoteCleaner`, which checks notes against the audio and removes false repeats of ringing strings and overtones | Core ML |
| `Fingering` | `ShapeEnumerator` (one note per string, max fret span), `FingeringOptimizer` (Viterbi over chord-shape candidates, with hand position carried across open strings), pluggable `FingeringCostModel`s, `TabArranger` (filter → tempo/grid → chords → fingering) | – |
| `TabExport` | ASCII tab, Standard MIDI File, MusicXML with a TAB staff (string/fret) | – |
| `Pipeline` | `TranscriptionPipeline` (load → separate → transcribe → arrange, per-stage progress, cancellation, injected stages), `ModelStore` | all of the above |
| `Playback` | `MixerState` (sample-accurate multitrack mix, seek, A–B loop), `PlaybackSession` (AVAudioEngine + source node + time-pitch), `TabSynthesizer` (offline AUSampler render), `NoteTimeIndex` (sounding notes at time t), `SynthScore`, `TimelineLayout` (timeline geometry, hit testing, grid lines), `FollowScroller` | TabCore (+ AVFoundation) |
| `tab-cli` | Command-line front end (`--playback-check` runs the real audio engine) | Pipeline, Playback |

App (`App/`): `TranscriptionViewModel` (`@Observable`, `@MainActor`) owns the pipeline task, per-stage progress, the result and exports. `PlayerViewModel` owns playback: loading tracks, synth re-rendering, transport, loop, mixer and video sync. Changing a tab setting (tuning, capo, strategy, tempo, grid) re-runs only the cheap arranging step on the cached notes, not the neural models. Views: `SourceSection` (drop/choose a file, YouTube link), `SettingsSection`, `PipelineProgressView`, `PlayerControls` (transport, mixer, video), `TabTimelineView` (+ `TimelineCanvas`), `TablatureView`, `ExportMenu`.

### Fingering strategies

All strategies run the same Viterbi search and differ only in their cost weights (`FingeringStrategy.costModel()`):

- **Lowest position**: prefers low frets and open strings (beginner friendly).
- **Minimal movement**: strongly penalises hand shifts.
- **Fixed position**: keeps fretted notes in a 4-fret box from a chosen fret.
- **Chord shapes**: compact voicings on adjacent strings, with moderate movement.

Hard constraints: one note per string, maximum stretch (default 4 frets). Notes out of range, or more simultaneous notes than strings, are dropped and counted.

## Models

| Model | Purpose | Size | License | Source |
|---|---|---|---|---|
| HT-Demucs 6-stem (`htdemucs_6s`), MLX safetensors | Guitar isolation | 110 MB | MIT | [iky1e/demucs-mlx](https://huggingface.co/iky1e/demucs-mlx) @ `3ff2e58`, converted from [facebookresearch/demucs](https://github.com/facebookresearch/demucs) |
| Basic Pitch ICASSP 2022 (`nmp.mlpackage`) | Polyphonic notes | 0.3 MB | Apache-2.0 | [spotify/basic-pitch](https://github.com/spotify/basic-pitch) @ `fa5997a` |

`scripts/download_models.sh` pins both to exact revisions, checks the Demucs weights' SHA-256 and pre-compiles the Core ML model. Models are never committed (see `.gitignore`). The app looks for them in `$GUITARTAB_MODELS_DIR`, then in `Models/` inside the app bundle, then in `~/Library/Application Support/GuitarTabTranscriber/Models`.

Third-party Swift packages: `mlx-swift` (MIT, Apple) and `YouTubeKit` (MIT). Nothing else.

## Tests

```bash
cd Packages/TabCore && swift test                                   # 146 package tests (Swift Testing)
xcodebuild -project GuitarTabTranscriber.xcodeproj -scheme GuitarTabTranscriber -destination 'platform=macOS' test   # 11 app tests
```

What the tests cover:
- Fingering: shape enumeration constraints, each strategy's behaviour, Viterbi against greedy, hand tracking across open strings, dropping unplayable notes.
- Basic Pitch post-processing on synthetic tensors: windowing/unwrapping and frame times checked against the reference formulas, onset and melodia notes, inferred onsets, frequency limits, pitch bends.
- Note cleaning on synthesized plucks: ringing strings and overtones removed; real repeats, octaves and strummed chords kept.
- Tempo: slow picked patterns aren't read at double speed; the beat follows a player who speeds up and slows down.
- If the model is installed, the real Core ML Basic Pitch model on a synthesized arpeggio.
- Audio decoding and resampling of generated WAV/AAC sine files.
- Tempo estimation and quantization.
- ASCII, MIDI and MusicXML export, with MIDI parsed back and MusicXML checked via XPath.
- Pipeline orchestration with fake stages: stage order, skipping separation, cancellation.
- GPU lifetime: the app tests run the real Demucs model with Metal API validation on, including cancel mid-separation and restart (skipped if the models aren't installed).
- Chords: every chord type, progressions, arpeggios, embellishments, shapes in six tunings/capos, and all exports.
- YouTube: link normalization (watch, youtu.be, shorts, embed, live, music; playlist and time parameters dropped) and the chunked downloader against an in-memory server (chunks, progress, retries, refusals). Live YouTube access is not covered by tests.
- The app's view model: running, re-arranging and exporting.
- Playback: mixing, gain and mute, sample-accurate loop wrap, end of media, clamping, sounding-note lookup, synth event ordering, timeline geometry and hit testing, follow-scroll, real synth rendering (silence before the first note, sound at each note), and the session's transport state.
- The player view model: loading real audio, seek, loop, playing at 50% speed on the real audio engine and checking the clock, re-rendering after re-tabbing.
- A snapshot test that renders the timeline to `$TMPDIR/GuitarTabTranscriberSnapshots/timeline.png`.

## Known gaps / next steps

- **Playback:**
  - The video sync path is only exercised in code: I haven't run it against a real video file yet.
  - When a loop wraps, the video jumps back within about 0.5 s rather than on the exact frame.
  - A long song keeps the original, the stem and the synth in memory as float PCM (about 85 MB per track for 4 minutes).
  - The built-in GM guitar sounds basic; drop in a better SoundFont if you want.

- **Sandbox is off** (`ENABLE_APP_SANDBOX: NO`), so the app can read models from Application Support and download from YouTube. Before distributing: sandbox the app, add the network-client entitlement, and bundle or copy the models into the container.
- **Rhythm**: the beat follows tempo changes, but the meter is always 4/4, so an extra half bar shifts the bar lines after it. No swing or time-signature detection. Setting the BPM manually gives a fixed grid.
- **Transcription errors**: Basic Pitch adds repeats of ringing strings and overtones. "Remove false repeats" (on by default) takes most of them out, at the cost of some real notes, mainly quiet ones and octaves. It is also weak on distorted guitar. The "Note sensitivity" slider only applies on the next run. Raw activations aren't cached yet, so changing thresholds re-runs the model.
- **Separation**: Demucs' guitar stem is good on rock/pop mixes but can miss clean or synth-like guitars; try "Include other stem" for those. Long songs take a lot of memory on 8 GB Macs.
- **Techniques** (bends, slides, hammer-ons) aren't notated yet, although pitch bends are already extracted per note.
- **YouTube** extraction depends on YouTube's private API and can break; it's pinned to a YouTubeKit main-branch revision. Audio is fetched with HTTP `Range` requests because YouTube throttles a plain GET to about playback speed. Timings are logged under subsystem `com.guitartabtranscriber`, category `YouTube`. Only download content you have the rights to.
- The fingering costs are hand-tuned. A learned cost model (e.g. trained on GuitarSet or DadaGP) would be the natural next step.
