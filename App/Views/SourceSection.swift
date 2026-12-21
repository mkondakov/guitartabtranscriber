import SwiftUI
import TabCore
import UniformTypeIdentifiers

struct SourceSection: View {
    @Environment(TranscriptionViewModel.self) private var model
    @State private var importing = false
    @State private var dropTargeted = false
    @State private var linkError = false

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 10) {
            Text("Source").font(.headline)

            VStack(spacing: 6) {
                Image(systemName: sourceIcon).font(.largeTitle).foregroundStyle(.secondary)
                Text(model.source?.displayName ?? "Drop an audio or video file")
                    .font(.callout)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .truncationMode(.middle)
                Button("Choose File…") { importing = true }
            }
            .frame(maxWidth: .infinity)
            .padding()
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [6]))
                    .foregroundStyle(dropTargeted ? Color.accentColor : Color.secondary.opacity(0.5))
            )
            .dropDestination(for: URL.self) { urls, _ in
                guard let url = urls.first(where: \.isFileURL) else { return false }
                model.selectFile(url)
                return true
            } isTargeted: { dropTargeted = $0 }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.audio, .movie, .audiovisualContent]) { result in
                if case .success(let url) = result { model.selectFile(url) }
            }

            HStack {
                TextField("YouTube link", text: $model.youtubeText)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(useLink)
                Button("Use", action: useLink)
                    .disabled(model.youtubeText.isEmpty)
            }
            if linkError {
                Text("That doesn't look like a YouTube link.").font(.caption).foregroundStyle(.red)
            }
        }
    }

    private var sourceIcon: String {
        switch model.source {
        case .youtube: "play.rectangle"
        case .file: "waveform"
        case nil: "square.and.arrow.down"
        }
    }

    private func useLink() {
        linkError = !model.useYouTubeLink(model.youtubeText)
    }
}
