import SwiftUI

@main
struct GuitarTabTranscriberApp: App {
    @State private var model = TranscriptionViewModel()

    var body: some Scene {
        WindowGroup("Guitar Tab Transcriber") {
            ContentView()
                .environment(model)
                .frame(minWidth: 900, minHeight: 560)
        }
        .commands {
            CommandGroup(after: .newItem) {
                Button("Transcribe") { model.start() }
                    .keyboardShortcut("r")
                    .disabled(!model.canStart)
                Button("Stop") { model.cancel() }
                    .keyboardShortcut(".")
                    .disabled(!model.isRunning)
            }
        }
    }
}
