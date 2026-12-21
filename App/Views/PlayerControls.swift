import AVKit
import Playback
import SwiftUI

/// Play/pause, position, speed, loop and mixer.
struct TransportBar: View {
    @Environment(PlayerViewModel.self) private var player
    @State private var showMixer = false

    var body: some View {
        @Bindable var player = player
        HStack(spacing: 12) {
            Button { player.skip(by: -5) } label: { Image(systemName: "gobackward.5") }
                .buttonStyle(.borderless)
                .keyboardShortcut(.leftArrow, modifiers: [])
            Button { player.togglePlay() } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").frame(width: 18)
            }
            .keyboardShortcut(.space, modifiers: [])
            .disabled(!player.isLoaded)
            Button { player.skip(by: 5) } label: { Image(systemName: "goforward.5") }
                .buttonStyle(.borderless)
                .keyboardShortcut(.rightArrow, modifiers: [])

            TimelineView(.periodic(from: .now, by: 0.1)) { _ in
                HStack(spacing: 8) {
                    Text(Self.format(player.currentTime)).monospacedDigit().frame(width: 56, alignment: .trailing)
                    Slider(value: Binding(get: { player.currentTime }, set: { player.seek(to: $0) }),
                           in: 0...max(player.duration, 0.1))
                    Text(Self.format(player.duration)).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            .font(.caption)

            Picker("Speed", selection: $player.rate) {
                ForEach(PlayerViewModel.speeds, id: \.self) { Text("\(Int($0 * 100))%").tag($0) }
            }
            .frame(width: 130)
            .help("Slow down without changing pitch")

            if let loop = player.loop {
                HStack(spacing: 4) {
                    Image(systemName: "repeat").foregroundStyle(Color.accentColor)
                    Text("\(Self.format(loop.lowerBound))–\(Self.format(loop.upperBound))").font(.caption).monospacedDigit()
                    Button { player.setLoop(nil) } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.borderless)
                        .help("Clear loop")
                }
            }

            Button { showMixer.toggle() } label: { Image(systemName: "slider.horizontal.3") }
                .help("Mixer")
                .popover(isPresented: $showMixer, arrowEdge: .bottom) { MixerView().padding() }
        }
    }

    static func format(_ t: TimeInterval) -> String {
        guard t.isFinite else { return "0:00.0" }
        let tenths = Int((t * 10).rounded(.down))
        return String(format: "%d:%02d.%d", tenths / 600, (tenths / 10) % 60, tenths % 10)
    }
}

struct MixerView: View {
    @Environment(PlayerViewModel.self) private var player

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Mixer").font(.headline)
            ForEach(TrackID.allCases) { id in
                let available = player.availableTracks.contains(id)
                HStack {
                    Button {
                        player.mixes[id, default: TrackMix()].muted.toggle()
                    } label: {
                        Image(systemName: (player.mixes[id]?.muted ?? false) ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .frame(width: 18)
                    }
                    .buttonStyle(.borderless)
                    Text(id.title).frame(width: 110, alignment: .leading)
                    Slider(value: Binding(
                        get: { Double(player.mixes[id]?.volume ?? 1) },
                        set: { player.mixes[id, default: TrackMix()].volume = Float($0) }
                    ), in: 0...1.5)
                    .frame(width: 160)
                    if id == .synth && player.isRenderingSynth { ProgressView().controlSize(.mini) }
                }
                .disabled(!available)
                .opacity(available ? 1 : 0.4)
                .help(available ? "" : unavailableReason(id))
            }
            Picker("Synth sound", selection: Binding(get: { player.synthProgram }, set: { player.synthProgram = $0 })) {
                ForEach(TabSynthesizer.Program.allCases, id: \.self) { Text($0.title) }
            }
            .frame(width: 300)
        }
    }

    private func unavailableReason(_ id: TrackID) -> String {
        switch id {
        case .original: "The original could not be decoded."
        case .guitar: "Run with “Isolate guitar” on to get the guitar stem."
        case .synth: "The tab synth is still rendering."
        }
    }
}

/// AVPlayerView without its own controls; the transport bar drives it.
struct VideoView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .none
        view.videoGravity = .resizeAspect
        view.player = player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }
}

/// Everything below the pipeline progress once a transcription exists.
struct PlayerPanel: View {
    @Environment(PlayerViewModel.self) private var player

    var body: some View {
        VStack(spacing: 8) {
            if let video = player.videoPlayer {
                VideoView(player: video)
                    .frame(minHeight: 160, idealHeight: 240, maxHeight: 320)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            TransportBar()
            if let message = player.errorMessage {
                Text(message).font(.caption).foregroundStyle(.orange)
            }
            if player.isPreparing {
                HStack { ProgressView().controlSize(.small); Text("Preparing playback…").font(.caption) }
            }
        }
    }
}
