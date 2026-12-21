import SwiftUI
import UniformTypeIdentifiers

struct ExportMenu: View {
    @Environment(TranscriptionViewModel.self) private var model
    @State private var pending: TranscriptionViewModel.ExportKind?
    @State private var document: ExportDocument?
    @State private var errorMessage: String?

    var body: some View {
        Menu("Export", systemImage: "square.and.arrow.up") {
            ForEach(TranscriptionViewModel.ExportKind.allCases) { kind in
                Button(kind.title) { prepare(kind) }
                    .disabled(!model.canExport(kind))
            }
        }
        .disabled(model.tablature == nil)
        .fileExporter(
            isPresented: Binding(get: { document != nil }, set: { if !$0 { document = nil } }),
            document: document,
            contentType: pending?.contentType ?? .data,
            defaultFilename: model.suggestedBaseName
        ) { result in
            if case .failure(let error) = result { errorMessage = error.localizedDescription }
            document = nil
        }
        .alert("Export failed", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK") {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func prepare(_ kind: TranscriptionViewModel.ExportKind) {
        do {
            pending = kind
            document = ExportDocument(data: try model.exportData(kind), contentType: kind.contentType)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// In-memory file for `fileExporter`.
struct ExportDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.data] }
    static var writableContentTypes: [UTType] { [.plainText, .midi, .xml, .wav, .data] + [UTType(filenameExtension: "musicxml")].compactMap { $0 } }

    var data: Data
    var contentType: UTType

    init(data: Data, contentType: UTType) {
        self.data = data
        self.contentType = contentType
    }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
        contentType = .data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
