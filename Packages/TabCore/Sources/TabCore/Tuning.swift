import Foundation

/// Open-string pitches of a fretted instrument.
///
/// `strings[0]` is the highest-pitched string — "string 1", the top line of a tab —
/// and the last element is the lowest string, matching how tablature is printed.
public struct Tuning: Hashable, Sendable, Codable, Identifiable {
    public var name: String
    public var strings: [Int]

    public var id: String { name + strings.map(String.init).joined(separator: ",") }

    public init(name: String, strings: [Int]) {
        precondition(!strings.isEmpty)
        self.name = name
        self.strings = strings
    }

    public var stringCount: Int { strings.count }

    /// Short label per string, lowest string upper-case like the usual "E A D G B e".
    public var stringLabels: [String] {
        let lowest = strings.count - 1
        return strings.enumerated().map { index, midi in
            let name = PitchName.name(for: midi, withOctave: false)
            return index == lowest ? name : (index == 0 && name == PitchName.name(for: strings[lowest], withOctave: false) ? name.lowercased() : name)
        }
    }

    public static let standard = Tuning(name: "Standard (EADGBE)", strings: [64, 59, 55, 50, 45, 40])
    public static let dropD = Tuning(name: "Drop D", strings: [64, 59, 55, 50, 45, 38])
    public static let halfStepDown = Tuning(name: "Half step down", strings: [63, 58, 54, 49, 44, 39])
    public static let dadgad = Tuning(name: "DADGAD", strings: [62, 57, 55, 50, 45, 38])
    public static let openG = Tuning(name: "Open G", strings: [62, 59, 55, 50, 43, 38])
    public static let sevenString = Tuning(name: "7-string (BEADGBE)", strings: [64, 59, 55, 50, 45, 40, 35])
    public static let bass = Tuning(name: "Bass (EADG)", strings: [43, 38, 33, 28])

    public static let presets: [Tuning] = [.standard, .dropD, .halfStepDown, .dadgad, .openG, .sevenString, .bass]
}

/// Physical instrument the tab is written for.
public struct Instrument: Hashable, Sendable, Codable {
    public var tuning: Tuning
    /// Capo fret (0 = none). Tab fret numbers are written relative to the capo.
    public var capo: Int
    /// Highest fret on the neck (relative to the nut).
    public var fretCount: Int

    public init(tuning: Tuning = .standard, capo: Int = 0, fretCount: Int = 22) {
        self.tuning = tuning
        self.capo = max(0, capo)
        self.fretCount = fretCount
    }

    /// Sounding pitch of a string with the capo applied.
    public func openPitch(ofString string: Int) -> Int { tuning.strings[string] + capo }

    /// Highest tab fret number playable above the capo.
    public var maxRelativeFret: Int { max(0, fretCount - capo) }

    public var pitchRange: ClosedRange<Int> {
        let low = (tuning.strings.min() ?? 0) + capo
        let high = (tuning.strings.max() ?? 0) + fretCount
        return low...high
    }

    /// Every (string, fret) that sounds `pitch`, highest string first.
    public func positions(for pitch: Int) -> [TabPosition] {
        tuning.strings.indices.compactMap { string in
            let fret = pitch - openPitch(ofString: string)
            return (0...maxRelativeFret).contains(fret) ? TabPosition(string: string, fret: fret) : nil
        }
    }

    public func pitch(at position: TabPosition) -> Int { openPitch(ofString: position.string) + position.fret }
}
