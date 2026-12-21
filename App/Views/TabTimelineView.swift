import Playback
import SwiftUI
import TabCore

/// Horizontally scrolling tab on a real-time axis (x = seconds in the recording).
///
/// The ScrollView only provides scrolling; its content is an invisible spacer that receives clicks
/// and drags. A Canvas behind it draws the visible window each frame (strings, bar lines, loop
/// region, notes, playhead), so long songs cost nothing beyond what is on screen.
struct TabTimelineView: View {
    @Environment(PlayerViewModel.self) private var player
    @State private var scrollPosition = ScrollPosition(edge: .leading)
    @State private var offset: CGFloat = 0
    @State private var viewportWidth: CGFloat = 800
    @State private var dragStart: TimeInterval?
    @State private var dragCurrent: TimeInterval?
    @State private var zoom: CGFloat = 140

    private var layout: TimelineLayout {
        TimelineLayout(duration: max(player.duration, player.noteIndex.endTime), stringCount: player.stringCount, pixelsPerSecond: zoom,
                       topInset: player.chords.isEmpty ? 26 : TimelineLayout.chordTopInset)
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            ScrollView(.horizontal) {
                Color.clear
                    .frame(width: layout.contentWidth, height: layout.height)
                    .contentShape(Rectangle())
                    .gesture(interaction)
            }
            .scrollPosition($scrollPosition)
            .onScrollGeometryChange(for: CGFloat.self, of: { $0.contentOffset.x }) { _, new in offset = new }
            .onScrollGeometryChange(for: CGFloat.self, of: { $0.containerSize.width }) { _, new in viewportWidth = new }
            .onScrollPhaseChange { _, phase in
                // The user grabbed the timeline: stop following until they turn it back on.
                if phase == .interacting || phase == .tracking { player.followPlayhead = false }
            }
            .background {
                TimelineView(.animation(paused: !player.isPlaying)) { context in
                    let now = player.currentTime
                    TimelineCanvas(layout: layout, offset: offset, now: now, notes: player.noteIndex, grid: player.grid,
                                   stringLabels: player.stringLabels, loop: player.loop, selection: dragRegion, chords: player.chords)
                        .onChange(of: context.date) { follow(now: player.currentTime) }
                }
            }
            .frame(height: layout.height + 14)
            .background(Color(nsColor: .textBackgroundColor))
        }
        .onChange(of: player.displayTime) { _, t in if !player.isPlaying { follow(now: t, onlyIfHidden: true) } }
    }

    private var toolbar: some View {
        HStack(spacing: 12) {
            Text("Click a note to jump there · drag to loop a section")
                .font(.caption).foregroundStyle(.secondary)
            Spacer()
            Toggle("Follow playhead", isOn: Binding(get: { player.followPlayhead }, set: { player.followPlayhead = $0 }))
                .toggleStyle(.checkbox)
                .font(.caption)
            Image(systemName: "minus.magnifyingglass").foregroundStyle(.secondary)
            Slider(value: $zoom, in: 50...400).frame(width: 110).controlSize(.small)
            Image(systemName: "plus.magnifyingglass").foregroundStyle(.secondary)
        }
        .padding(.horizontal)
        .padding(.vertical, 6)
    }

    // MARK: Interaction

    private var interaction: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if abs(value.translation.width) > 4 {
                    dragStart = layout.time(forX: value.startLocation.x)
                    dragCurrent = layout.time(forX: value.location.x)
                }
            }
            .onEnded { value in
                defer { dragStart = nil; dragCurrent = nil }
                if let a = dragStart, let b = dragCurrent {
                    player.setLoop(LoopRegion.make(from: a, to: b, duration: player.duration))
                } else if let note = layout.hitTest(value.location, in: player.noteIndex) {
                    player.seek(to: note.start)
                } else {
                    player.seek(to: layout.time(forX: value.location.x))
                }
            }
    }

    private func follow(now: TimeInterval, onlyIfHidden: Bool = false) {
        guard player.followPlayhead || onlyIfHidden else { return }
        let scroller = FollowScroller(mode: onlyIfHidden ? .paged : .continuous)
        if let target = scroller.offset(forPlayheadX: layout.x(for: now), currentOffset: offset,
                                        viewportWidth: viewportWidth, contentWidth: layout.contentWidth) {
            scrollPosition.scrollTo(x: target)
        }
    }

    private var dragRegion: ClosedRange<TimeInterval>? {
        guard let a = dragStart, let b = dragCurrent else { return nil }
        return min(a, b)...max(a, b)
    }
}

/// Draws the visible window of the timeline. Separate from the scrolling/gesture code so it can be
/// rendered on its own (previews, snapshot tests).
struct TimelineCanvas: View {
    let layout: TimelineLayout
    let offset: CGFloat
    let now: TimeInterval
    let notes: NoteTimeIndex
    let grid: BeatGrid?
    let stringLabels: [String]
    let loop: ClosedRange<TimeInterval>?
    let selection: ClosedRange<TimeInterval>?
    var chords: [ChordSpan] = []

    var body: some View {
        Canvas { ctx, size in draw(in: &ctx, size: size, now: now) }
    }

    // MARK: Drawing

    private func draw(in ctx: inout GraphicsContext, size: CGSize, now: TimeInterval) {
        let visible = layout.visibleTimeRange(offset: offset, width: size.width)
        func sx(_ t: TimeInterval) -> CGFloat { layout.x(for: t) - offset }

        // Loop region (and in-progress drag selection).
        for region in [loop, selection].compactMap({ $0 }) {
            let rect = CGRect(x: sx(region.lowerBound), y: 0, width: sx(region.upperBound) - sx(region.lowerBound), height: size.height)
            ctx.fill(Path(rect), with: .color(.accentColor.opacity(0.12)))
            ctx.stroke(Path(rect), with: .color(.accentColor.opacity(0.5)), lineWidth: 1)
        }

        // Beat and bar lines from the tempo grid.
        if let grid = grid {
            for line in layout.gridLines(grid, in: visible) {
                let x = sx(line.time)
                let top = layout.y(forString: 0) - 6
                let bottom = layout.y(forString: layout.stringCount - 1) + 6
                var p = Path()
                p.move(to: CGPoint(x: x, y: top))
                p.addLine(to: CGPoint(x: x, y: bottom))
                ctx.stroke(p, with: .color(.secondary.opacity(line.measure != nil ? 0.45 : 0.12)), lineWidth: 1)
                if let m = line.measure {
                    ctx.draw(Text("\(m)").font(.caption2).foregroundStyle(.secondary), at: CGPoint(x: x + 3, y: 8), anchor: .leading)
                }
            }
        }

        // Guessed chords: name with the shape below it, the current one highlighted.
        for (i, chord) in chords.enumerated() where chord.start <= visible.upperBound && chord.end >= visible.lowerBound {
            let x = sx(chord.start)
            let room = i + 1 < chords.count ? sx(chords[i + 1].start) - x : .infinity
            let isCurrent = chord.start <= now && now < chord.end
            let color: Color = isCurrent ? .accentColor : .primary
            guard room >= 18 else { continue }
            ctx.draw(Text(chord.name).font(.system(size: 14, weight: .bold)).foregroundStyle(color),
                     at: CGPoint(x: x, y: 24), anchor: .leading)
            if let shape = chord.voicing?.description, room >= CGFloat(shape.count) * 7 + 4 {
                ctx.draw(Text(shape).font(.system(size: 11, design: .monospaced)).foregroundStyle(isCurrent ? color : .secondary),
                         at: CGPoint(x: x, y: 40), anchor: .leading)
            }
        }

        // Strings.
        for s in 0..<layout.stringCount {
            let y = layout.y(forString: s)
            var p = Path()
            p.move(to: CGPoint(x: 0, y: y))
            p.addLine(to: CGPoint(x: size.width, y: y))
            ctx.stroke(p, with: .color(.secondary.opacity(0.35)), lineWidth: 1)
        }

        // Notes: sustain line + fret number bubble; sounding notes highlighted.
        let active = Set(notes.active(at: now).map(\.id))
        for note in notes.notes(overlapping: visible) {
            let y = layout.y(forString: note.string)
            let x0 = sx(note.start), x1 = sx(note.end)
            let isActive = active.contains(note.id)
            let color: Color = isActive ? .accentColor : .primary
            var sustain = Path()
            sustain.move(to: CGPoint(x: x0, y: y))
            sustain.addLine(to: CGPoint(x: x1, y: y))
            ctx.stroke(sustain, with: .color(color.opacity(isActive ? 0.8 : 0.25)), lineWidth: 3)

            let label = "\(note.fret)"
            let width: CGFloat = label.count > 1 ? 20 : 14
            let bubble = Path(roundedRect: CGRect(x: x0 - width / 2, y: y - 8, width: width, height: 16), cornerRadius: 4)
            ctx.fill(bubble, with: isActive ? .color(.accentColor) : .color(Color(nsColor: .textBackgroundColor)))
            ctx.stroke(bubble, with: .color(color.opacity(0.6)), lineWidth: 1)
            ctx.draw(Text(label).font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(isActive ? Color.white : Color.primary),
                     at: CGPoint(x: x0, y: y))
        }

        // String names pinned to the left edge.
        let labelBackground = Path(CGRect(x: 0, y: 0, width: 22, height: size.height))
        ctx.fill(labelBackground, with: .color(Color(nsColor: .textBackgroundColor).opacity(0.9)))
        for (s, name) in stringLabels.enumerated() where s < layout.stringCount {
            ctx.draw(Text(name).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary),
                     at: CGPoint(x: 11, y: layout.y(forString: s)))
        }

        // Playhead.
        let px = sx(now)
        var head = Path()
        head.move(to: CGPoint(x: px, y: 0))
        head.addLine(to: CGPoint(x: px, y: size.height))
        ctx.stroke(head, with: .color(.red), lineWidth: 1.5)
    }

}
