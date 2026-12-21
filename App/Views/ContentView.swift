import SwiftUI

struct ContentView: View {
    @Environment(TranscriptionViewModel.self) private var model

    var body: some View {
        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 300, ideal: 320, max: 380)
        } detail: {
            DetailView()
        }
        .environment(model.player)
    }
}

struct SidebarView: View {
    @Environment(TranscriptionViewModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                SourceSection()
                Divider()
                SettingsSection()
                Divider()
                ModelStatusSection()
            }
            .padding()
        }
    }
}

struct DetailView: View {
    @Environment(TranscriptionViewModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            if model.phase != .idle || model.result != nil {
                PipelineProgressView()
                    .padding()
                Divider()
            }
            if case .failed(let message) = model.phase {
                ContentUnavailableView("Transcription failed", systemImage: "exclamationmark.triangle", description: Text(message))
            } else if model.tablature != nil {
                ResultView()
            } else if model.isRunning {
                ContentUnavailableView("Working…", systemImage: "waveform", description: Text("The tab will appear here."))
            } else {
                ContentUnavailableView(
                    "No transcription yet",
                    systemImage: "guitars",
                    description: Text("Choose an audio or video file, or paste a YouTube link, then press Transcribe.")
                )
            }
        }
        .toolbar {
            ToolbarItemGroup {
                if model.isRunning {
                    Button("Stop", systemImage: "stop.fill") { model.cancel() }
                } else {
                    Button("Transcribe", systemImage: "play.fill") { model.start() }
                        .disabled(!model.canStart)
                }
                ExportMenu()
            }
        }
    }
}

/// Player + tab, as a scrolling timeline synced to playback or as plain ASCII text.
struct ResultView: View {
    enum Mode: String, CaseIterable { case timeline = "Timeline", text = "Text tab" }
    @State private var mode: Mode = .timeline

    var body: some View {
        VStack(spacing: 0) {
            PlayerPanel()
                .padding(.horizontal)
                .padding(.vertical, 8)
            Divider()
            HStack {
                Picker("View", selection: $mode) {
                    ForEach(Mode.allCases, id: \.self) { Text($0.rawValue) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 220)
                Spacer()
            }
            .padding(.horizontal)
            .padding(.top, 6)
            switch mode {
            case .timeline:
                VStack(spacing: 0) {
                    TabTimelineView()
                    Divider()
                    TablatureView(showsText: false)
                    Spacer(minLength: 0)
                }
            case .text:
                TablatureView()
            }
        }
    }
}

#Preview {
    ContentView()
        .environment(TranscriptionViewModel())
        .frame(width: 1000, height: 640)
}
