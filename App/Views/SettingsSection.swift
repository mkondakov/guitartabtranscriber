import Chords
import Fingering
import SwiftUI
import TabCore

struct SettingsSection: View {
    @Environment(TranscriptionViewModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 14) {
            Text("Audio").font(.headline)
            Toggle("Isolate guitar (Demucs)", isOn: $model.separateGuitar)
                .help("Turn off for recordings of solo guitar; it is much faster.")
            if model.separateGuitar {
                Toggle("Include \"other\" stem", isOn: $model.includeOtherStem)
                    .help("Mixes Demucs' 'other' stem into the guitar stem; helps with clean or synth-like guitar tones.")
                    .padding(.leading, 18)
            }
            LabeledContent("Note sensitivity") {
                Slider(value: onsetSensitivity, in: 0...1)
            }
            .help("Lower onset threshold = more notes detected. Applies on the next run.")
            Toggle("Remove false repeats", isOn: $model.cleanNotes)
                .help("Leaves out ringing strings reported again without a new pluck, and overtones reported as notes. Applies on the next run.")

            Divider()
            Text("Tab").font(.headline).padding(.top, 4)

            Picker("Tuning", selection: $model.arrangement.instrument.tuning) {
                ForEach(Tuning.presets) { Text($0.name).tag($0) }
            }
            Stepper("Capo: \(model.arrangement.instrument.capo == 0 ? "none" : "fret \(model.arrangement.instrument.capo)")",
                    value: $model.arrangement.instrument.capo, in: 0...12)

            Picker("Fingering", selection: $model.arrangement.strategy) {
                ForEach(FingeringStrategy.allCases) { Text($0.title).tag($0) }
            }
            Text(strategyHelp).font(.caption).foregroundStyle(.secondary)
            if model.arrangement.strategy == .fixedPosition {
                Stepper("Box starts at fret \(model.arrangement.anchorFret)", value: $model.arrangement.anchorFret, in: 1...17)
            }
            Stepper("Max stretch: \(model.arrangement.constraints.maxFretSpan) frets",
                    value: $model.arrangement.constraints.maxFretSpan, in: 2...7)

            Toggle("Guess chords", isOn: $model.arrangement.chords.isEnabled)
                .help("For songs built around chords: writes each chord and its shape above the tab, and fingers the notes from that shape.")
            if model.arrangement.chords.isEnabled {
                Picker("Chord changes", selection: $model.arrangement.chords.changeRate) {
                    ForEach(ChordChangeRate.allCases) { Text($0.title).tag($0) }
                }
                .help("How often the chord may change. Lower it if embellishments show up as chords.")
                .padding(.leading, 18)
            }

            Toggle("Simplify / normalize tab", isOn: $model.arrangement.simplification.isEnabled)
                .help("Leaves out lone notes far from where the hand is, which are usually transcription errors.")
            if model.arrangement.simplification.isEnabled {
                Stepper("Largest jump: \(model.arrangement.simplification.maxJump) frets",
                        value: $model.arrangement.simplification.maxJump, in: 4...15)
                    .help("Lower = simpler tab. Chords and licks up the neck are kept.")
                    .padding(.leading, 18)
            }

            Toggle("Even picking pattern", isOn: $model.arrangement.evenPicking)
                .help("For fingerstyle songs: writes a steady pattern in eighth notes with one main note at a time and the bass on beats 1 and 3. Easier to read; fast runs are thinned out.")

            Toggle("Detect tempo", isOn: autoTempo)
            if let bpm = model.arrangement.bpm {
                Stepper("Tempo: \(Int(bpm)) BPM", value: bpmBinding(default: bpm), in: 30...260, step: 1)
            } else if let detected = model.tablature?.grid.bpm {
                Text("Detected: \(Int(detected.rounded())) BPM").font(.caption).foregroundStyle(.secondary)
            }
            Picker("Grid", selection: $model.arrangement.stepsPerBeat) {
                Text("8th notes").tag(2)
                Text("8th triplets").tag(3)
                Text("16th notes").tag(4)
            }
        }
    }

    private var strategyHelp: String {
        switch model.arrangement.strategy {
        case .lowestPosition: "Stays near the nut and uses open strings."
        case .minimalMovement: "Keeps the hand in place, even higher up the neck."
        case .fixedPosition: "Fits everything into a 4-fret box."
        case .chordShapes: "Prefers compact voicings on adjacent strings."
        }
    }

    /// Maps 0...1 to onset threshold 0.8...0.2 (right = more sensitive).
    private var onsetSensitivity: Binding<Double> {
        Binding(
            get: { Double((0.8 - model.noteDetection.onsetThreshold) / 0.6) },
            set: { model.noteDetection.onsetThreshold = Float(0.8 - $0 * 0.6) }
        )
    }

    private var autoTempo: Binding<Bool> {
        Binding(
            get: { model.arrangement.bpm == nil },
            set: { auto in
                model.arrangement.bpm = auto ? nil : (model.tablature?.grid.bpm.rounded() ?? 120)
            }
        )
    }

    private func bpmBinding(default value: Double) -> Binding<Double> {
        Binding(get: { model.arrangement.bpm ?? value }, set: { model.arrangement.bpm = $0 })
    }
}

struct ModelStatusSection: View {
    @Environment(TranscriptionViewModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Models").font(.headline)
            status("Basic Pitch (notes)", model.modelStatus.basicPitch)
            status("HT-Demucs 6-stem (guitar)", model.modelStatus.demucs)
            if !model.modelStatus.basicPitch || !model.modelStatus.demucs {
                Text("Run scripts/download_models.sh, then refresh.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Refresh") { model.refreshModelStatus() }
            }
            Text(model.models.directory.path)
                .font(.caption2).foregroundStyle(.tertiary)
                .textSelection(.enabled)
                .lineLimit(2)
                .truncationMode(.middle)
        }
    }

    private func status(_ name: String, _ ok: Bool) -> some View {
        Label(name, systemImage: ok ? "checkmark.circle.fill" : "xmark.circle.fill")
            .foregroundStyle(ok ? .green : .red)
            .font(.callout)
    }
}
