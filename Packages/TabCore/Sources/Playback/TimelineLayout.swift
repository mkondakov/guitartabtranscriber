import CoreGraphics
import Foundation
import TabCore

/// Geometry of the scrolling tab timeline: x is seconds in the source recording, one horizontal
/// line per string (string 0 = highest, drawn on top). Pure value type so it is unit-testable;
/// the SwiftUI Canvas only draws what this computes.
public struct TimelineLayout: Equatable, Sendable {
    public var pixelsPerSecond: CGFloat
    public var leadingInset: CGFloat
    public var trailingInset: CGFloat
    public var topInset: CGFloat
    public var bottomInset: CGFloat
    public var stringSpacing: CGFloat
    public var stringCount: Int
    public var duration: TimeInterval

    public init(duration: TimeInterval, stringCount: Int = 6, pixelsPerSecond: CGFloat = 140, stringSpacing: CGFloat = 22,
                leadingInset: CGFloat = 36, trailingInset: CGFloat = 80, topInset: CGFloat = 26, bottomInset: CGFloat = 18) {
        self.duration = max(0, duration)
        self.stringCount = max(1, stringCount)
        self.pixelsPerSecond = pixelsPerSecond
        self.stringSpacing = stringSpacing
        self.leadingInset = leadingInset
        self.trailingInset = trailingInset
        self.topInset = topInset
        self.bottomInset = bottomInset
    }

    public var contentWidth: CGFloat { leadingInset + CGFloat(duration) * pixelsPerSecond + trailingInset }
    public var height: CGFloat { topInset + CGFloat(stringCount - 1) * stringSpacing + bottomInset }

    public func x(for time: TimeInterval) -> CGFloat { leadingInset + CGFloat(time) * pixelsPerSecond }

    public func time(forX x: CGFloat) -> TimeInterval {
        max(0, min(duration, TimeInterval((x - leadingInset) / pixelsPerSecond)))
    }

    /// Extra room above the staff for chord names and shapes.
    public static let chordTopInset: CGFloat = 62

    public func y(forString string: Int) -> CGFloat { topInset + CGFloat(string) * stringSpacing }

    /// Nearest string to a y coordinate, nil if outside the staff by more than half a spacing.
    public func string(forY y: CGFloat) -> Int? {
        let raw = (y - topInset) / stringSpacing
        let index = Int(raw.rounded())
        guard index >= 0, index < stringCount, abs(raw - CGFloat(index)) <= 0.5 else { return nil }
        return index
    }

    /// Time range visible in a viewport scrolled to `offset` (content x of its left edge).
    public func visibleTimeRange(offset: CGFloat, width: CGFloat) -> ClosedRange<TimeInterval> {
        time(forX: offset)...time(forX: offset + width)
    }

    /// The note under a content-space point: same string, x between the note's head and its end.
    public func hitTest(_ point: CGPoint, in index: NoteTimeIndex, headRadius: CGFloat = 9) -> TimedNote? {
        guard let string = string(forY: point.y) else { return nil }
        let t = TimeInterval((point.x - leadingInset) / pixelsPerSecond)
        let slack = TimeInterval(headRadius / pixelsPerSecond)
        return index.notes(overlapping: (t - slack)...(t + slack))
            .filter { $0.string == string && x(for: $0.start) - headRadius <= point.x && point.x <= max(x(for: $0.end), x(for: $0.start) + headRadius) }
            .min { abs(x(for: $0.start) - point.x) < abs(x(for: $1.start) - point.x) }
    }

    public struct GridLine: Equatable, Sendable {
        public var time: TimeInterval
        /// 1-based measure number when the line is a bar line, nil for a beat line.
        public var measure: Int?
    }

    /// Beat and bar lines of the tempo grid inside `range` (measures counted from the grid origin).
    public func gridLines(_ grid: BeatGrid, in range: ClosedRange<TimeInterval>, maxLines: Int = 2000) -> [GridLine] {
        let beat = grid.beatDuration
        guard beat > 0 else { return [] }
        let firstBeat = Int(((range.lowerBound - grid.offset) / beat).rounded(.up))
        let lastBeat = Int(((range.upperBound - grid.offset) / beat).rounded(.down))
        guard firstBeat <= lastBeat else { return [] }
        return (firstBeat...min(lastBeat, firstBeat + maxLines)).compactMap { b in
            let t = grid.offset + Double(b) * beat
            guard t >= 0 else { return nil }
            let isBar = ((b % grid.beatsPerMeasure) + grid.beatsPerMeasure) % grid.beatsPerMeasure == 0
            return GridLine(time: t, measure: isBar ? Int((Double(b) / Double(grid.beatsPerMeasure)).rounded(.down)) + 1 : nil)
        }
    }
}

/// Decides where the timeline should scroll to keep the playhead in view.
public struct FollowScroller: Sendable {
    public enum Mode: Sendable { case continuous, paged }
    public var mode: Mode
    /// Where the playhead sits in the viewport (0 = left edge).
    public var anchor: CGFloat

    public init(mode: Mode = .continuous, anchor: CGFloat = 0.3) {
        self.mode = mode
        self.anchor = anchor
    }

    /// New scroll offset, or nil if the current one is fine.
    public func offset(forPlayheadX x: CGFloat, currentOffset: CGFloat, viewportWidth: CGFloat, contentWidth: CGFloat) -> CGFloat? {
        let maxOffset = max(0, contentWidth - viewportWidth)
        func clamp(_ v: CGFloat) -> CGFloat { max(0, min(maxOffset, v)) }
        switch mode {
        case .continuous:
            let target = clamp(x - viewportWidth * anchor)
            return abs(target - currentOffset) > 0.5 ? target : nil
        case .paged:
            let inView = x >= currentOffset + viewportWidth * 0.05 && x <= currentOffset + viewportWidth * 0.9
            return inView ? nil : clamp(x - viewportWidth * 0.05)
        }
    }
}
