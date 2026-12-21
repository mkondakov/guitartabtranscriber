import SwiftUI
import TabCore

struct TablatureView: View {
    @Environment(TranscriptionViewModel.self) private var model
    var showsText = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            summary
                .padding(.horizontal)
                .padding(.vertical, 8)
            if showsText {
                Divider()
                textTab
            }
        }
    }

    private var textTab: some View {
            ScrollView([.vertical, .horizontal]) {
                Text(model.tabText)
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
                    .fixedSize()
                    .padding()
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .background(Color(nsColor: .textBackgroundColor))
    }

    private var summary: some View {
        HStack(spacing: 16) {
            if let result = model.result, let tab = model.tablature {
                stat("Duration", String(format: "%d:%02d", Int(result.duration) / 60, Int(result.duration) % 60))
                stat("Notes", "\(result.notes.count)")
                stat("Tab events", "\(tab.events.count)")
                stat("Tempo", "\(Int(tab.grid.bpm.rounded())) BPM")
                if !tab.droppedNotes.isEmpty {
                    stat("Unplayable", "\(tab.droppedNotes.count)")
                        .help("Notes outside the instrument's range or too many at once.")
                }
                if !tab.simplifiedNotes.isEmpty {
                    stat("Simplified", "\(tab.simplifiedNotes.count)")
                        .help("Unlikely notes left out by Simplify / normalize tab.")
                }
            }
            Spacer()
        }
    }

    private func stat(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.callout.monospacedDigit())
        }
    }
}
