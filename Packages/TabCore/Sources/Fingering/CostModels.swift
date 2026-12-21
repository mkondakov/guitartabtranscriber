import Foundation
import TabCore

/// Scores shapes and the moves between them. Lower is better.
public protocol FingeringCostModel: Sendable {
    /// Cost of playing a shape in isolation.
    func shapeCost(_ shape: ChordShape) -> Double
    /// Cost of moving the fretting hand from `handPosition` (mean fret of the last fretted shape,
    /// nil if nothing has been fretted yet) to `next`, `timeGap` seconds after
    /// that last fretted shape.
    /// Open-string shapes don't move the hand, so the optimizer carries the hand position across them.
    func transitionCost(fromHandPosition handPosition: Double?, to next: ChordShape, timeGap: TimeInterval) -> Double
}

/// A linear cost model; every built-in strategy is a set of weights for it.
public struct WeightedCostModel: FingeringCostModel, Hashable {
    /// Cost per fret number of each fretted note (prefers the low end of the neck).
    public var fretHeight: Double = 0
    /// Cost of an open string (negative = bonus).
    public var openString: Double = 0
    /// Cost per fret of span inside a shape (squared).
    public var span: Double = 0.5
    /// Extra cost per fret of span beyond three (a real stretch).
    public var stretch: Double = 2
    /// Cost per fret above the fifth for each fretted note of a shape that also has open strings.
    public var openMix: Double = 0.5
    /// Cost per skipped string inside a chord.
    public var stringGap: Double = 0
    /// Cost per fret of hand movement between consecutive shapes.
    public var movement: Double = 0.5
    /// Extra cost per fret above `comfortableFretLimit`.
    public var highFret: Double = 0.2
    public var comfortableFretLimit: Int = 12
    /// If set, fretted notes outside [anchor, anchor + boxWidth] cost `outsideBox` per fret of distance.
    public var anchorFret: Int?
    public var boxWidth: Int = 3
    public var outsideBox: Double = 0

    public init() {}

    public func shapeCost(_ shape: ChordShape) -> Double {
        var cost = 0.0
        for position in shape.positions {
            if position.fret == 0 {
                cost += openString
            } else {
                cost += fretHeight * Double(position.fret)
                cost += highFret * Double(max(0, position.fret - comfortableFretLimit))
                if let anchor = anchorFret {
                    let low = max(1, anchor)
                    let high = low + boxWidth
                    if position.fret < low { cost += outsideBox * Double(low - position.fret) }
                    if position.fret > high { cost += outsideBox * Double(position.fret - high) }
                }
            }
        }
        cost += span * Double(shape.span * shape.span)
        cost += stretch * Double(max(0, shape.span - 3))
        if shape.openCount > 0 {
            for fret in shape.frettedFrets { cost += openMix * Double(max(0, fret - 5)) }
        }
        if shape.positions.count > 1 { cost += stringGap * Double(shape.stringGaps) }
        return cost
    }

    public func transitionCost(fromHandPosition handPosition: Double?, to next: ChordShape, timeGap: TimeInterval) -> Double {
        guard let a = handPosition, let b = next.centroid else { return 0 }
        // Fast passages make position shifts harder.
        let urgency = min(3, max(1, 0.4 / max(timeGap, 0.01)))
        return movement * abs(a - b) * urgency
    }
}

/// User-facing fingering strategies.
public enum FingeringStrategy: String, CaseIterable, Identifiable, Hashable, Sendable, Codable {
    /// Stay near the nut and use open strings: beginner-friendly.
    case lowestPosition
    /// Minimise hand shifts, even if that means higher frets.
    case minimalMovement
    /// Keep everything inside a 4-fret box starting at a chosen fret.
    case fixedPosition
    /// Prefer compact, adjacent-string chord voicings with moderate movement.
    case chordShapes

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .lowestPosition: "Lowest position"
        case .minimalMovement: "Minimal movement"
        case .fixedPosition: "Fixed position"
        case .chordShapes: "Chord shapes"
        }
    }

    public func costModel(anchorFret: Int = 5) -> WeightedCostModel {
        var m = WeightedCostModel()
        switch self {
        case .lowestPosition:
            m.fretHeight = 1.0
            m.openString = -0.5
            m.span = 0.3
            m.movement = 0.3
        case .minimalMovement:
            m.fretHeight = 0.15
            m.span = 0.5
            m.movement = 3.0
        case .fixedPosition:
            m.anchorFret = anchorFret
            m.outsideBox = 6
            m.fretHeight = 0.02
            // Open strings would let the hand "teleport" (they carry no position), so they are
            // only encouraged when the box is near the nut.
            m.openString = anchorFret <= 3 ? -0.2 : 1.5
            m.movement = 0.2
        case .chordShapes:
            m.fretHeight = 0.25
            m.openString = -0.3
            m.span = 1.0
            m.stringGap = 1.5
            m.movement = 1.0
            m.comfortableFretLimit = 9
            m.highFret = 0.5
        }
        return m
    }
}
