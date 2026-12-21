import AppKit
import Fingering
import Playback
import SwiftUI
import TabCore
import Testing
@testable import GuitarTabTranscriber

/// Renders the timeline canvas to a PNG (in $TMPDIR/GuitarTabTranscriberSnapshots) and checks it
/// isn't blank. Open the file to eyeball layout changes.
@MainActor
@Suite struct TimelineSnapshotTests {
    @Test func rendersTimelineWithActiveNotesLoopAndGrid() throws {
        let notes = [52, 55, 57, 59, 62, 59, 57, 55].enumerated().map { i, p in
            NoteEvent(start: 0.3 + Double(i) * 0.3, end: 0.3 + Double(i) * 0.3 + 0.28, pitch: p)
        } + [40, 47, 52, 55, 59, 64].map { NoteEvent(start: 2.7, end: 3.8, pitch: $0) }
        var settings = ArrangementSettings()
        settings.bpm = 100
        settings.chords.isEnabled = true
        settings.chords.changeRate = .perBar
        let tab = TabArranger.arrange(notes, settings: settings)
        let index = NoteTimeIndex(tablature: tab)
        let layout = TimelineLayout(duration: 4.5, stringCount: 6, pixelsPerSecond: 180, topInset: TimelineLayout.chordTopInset)
        #expect(tab.chords.contains { $0.name == "Em" && $0.voicing?.description == "022000" })

        let view = TimelineCanvas(layout: layout, offset: 0, now: 2.9, notes: index, grid: tab.grid,
                                  stringLabels: Tuning.standard.stringLabels, loop: 0.9...1.8, selection: nil, chords: tab.chords)
            .frame(width: 860, height: layout.height + 14)
            .background(Color.white)
            .environment(\.colorScheme, .light)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = try #require(renderer.nsImage)
        let tiff = try #require(image.tiffRepresentation)
        let png = try #require(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("GuitarTabTranscriberSnapshots")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("timeline.png")
        try png.write(to: url)
        print("Timeline snapshot: \(url.path)")

        // Not blank: there are clearly more than a handful of distinct colors.
        let rep = try #require(NSBitmapImageRep(data: tiff))
        var colors = Set<UInt32>()
        for x in stride(from: 0, to: rep.pixelsWide, by: 7) {
            for y in stride(from: 0, to: rep.pixelsHigh, by: 7) {
                if let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) {
                    colors.insert(UInt32(c.redComponent * 255) << 16 | UInt32(c.greenComponent * 255) << 8 | UInt32(c.blueComponent * 255))
                }
            }
        }
        #expect(colors.count > 10)
    }
}
