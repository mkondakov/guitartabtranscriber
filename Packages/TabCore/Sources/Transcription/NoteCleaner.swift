import Foundation
import TabCore

/// Removes notes that nobody played from a transcription, by checking them against the audio.
///
/// Note trackers make two typical mistakes on guitar, where strings keep ringing:
/// - **False repeats**: a ringing string is reported again each time another string is plucked.
///   A real pluck adds energy to the note's own partials; a ringing note only fades.
/// - **Overtones**: a string's 2nd, 3rd, 4th… partial is reported as a separate, quieter high note.
public struct NoteCleaner: Hashable, Sendable {
    /// Rise in the note's partials, in dB, that counts as a new pluck.
    public var minimumRise = 1.0
    /// A note on an overtone of a sounding lower note is kept from this fraction of its loudness.
    public var overtoneLoudness: Float = 0.8
    /// An attack with this many notes that are not overtones of each other is a strummed chord,
    /// where doubled octaves are normal: its overtones are kept.
    public var strumSize = 3
    /// Notes starting within this time belong to one attack.
    public var attackWindow: TimeInterval = 0.05
    /// A note that ended up to this long ago still counts as ringing.
    public var ringTail: TimeInterval = 0.15

    public init() {}

    /// Semitones from a string's pitch to its 2nd, 3rd, 4th, 5th and 6th partial.
    static let overtoneIntervals: Set<Int> = [12, 19, 24, 28, 31]
    static let partialCount = 6

    /// `audio` is the mono signal the notes were detected in. Returns the kept notes in time order.
    public func clean(_ notes: [NoteEvent], audio: [Float], sampleRate: Double) -> [NoteEvent] {
        var result: [NoteEvent] = []
        var heard: [NoteEvent] = [] // `result` with the lengths as detected
        var ringingUntil: [Int: TimeInterval] = [:]
        for attack in attacks(notes) {
            let time = attack[0].start
            // Loudest first, so a repeat is judged on the partials that no louder new note explains.
            var kept: [NoteEvent] = []
            for note in attack.sorted(by: { $0.amplitude > $1.amplitude }) {
                if let end = ringingUntil[note.pitch], end > time - ringTail,
                   rise(of: note, besides: kept, audio: audio, sampleRate: sampleRate) < minimumRise {
                    // Still the earlier note, which rings on.
                    if let earlier = result.lastIndex(where: { $0.pitch == note.pitch }), result[earlier].end > time - ringTail {
                        result[earlier].end = max(result[earlier].end, note.end)
                    }
                    continue
                }
                kept.append(note)
            }

            let independent = kept.filter { note in !kept.contains { Self.isOvertone(note, of: $0) } }
            if independent.count < strumSize {
                let sounding = kept + heard.filter { $0.end > time + 0.03 }
                kept = kept.filter { note in
                    let loudest = sounding.filter { Self.isOvertone(note, of: $0) }.map(\.amplitude).max()
                    return loudest.map { note.amplitude >= $0 * overtoneLoudness } ?? true
                }
            }
            result += kept
            heard += kept
            for note in attack { ringingUntil[note.pitch] = max(ringingUntil[note.pitch] ?? 0, note.end) }
        }
        return result.sorted { ($0.start, $0.pitch) < ($1.start, $1.pitch) }
    }

    private func attacks(_ notes: [NoteEvent]) -> [[NoteEvent]] {
        var groups: [[NoteEvent]] = []
        for note in notes.sorted(by: { ($0.start, $0.pitch) < ($1.start, $1.pitch) }) {
            if let first = groups.last?.first, note.start - first.start < attackWindow {
                groups[groups.count - 1].append(note)
            } else {
                groups.append([note])
            }
        }
        return groups
    }

    private static func isOvertone(_ note: NoteEvent, of lower: NoteEvent) -> Bool {
        overtoneIntervals.contains(note.pitch - lower.pitch)
    }

    /// Median level change of the note's partials across its onset, in dB. Partials shared with
    /// `others`, struck at the same moment, are ignored; if all are shared, the fundamental decides.
    private func rise(of note: NoteEvent, besides others: [NoteEvent], audio: [Float], sampleRate: Double) -> Double {
        let fundamental = PitchName.frequency(for: Double(note.pitch))
        let window = Int(0.093 * sampleRate)
        let gap = Int(0.015 * sampleRate) // keeps the attack noise itself out of both windows
        let onset = Int(note.start * sampleRate)
        func change(_ partial: Int) -> Double {
            let frequency = Double(partial) * fundamental
            guard frequency < sampleRate * 0.45 else { return 0 }
            let before = Self.level(audio, from: onset - gap - window, count: window, frequency: frequency / sampleRate)
            let after = Self.level(audio, from: onset + gap, count: window, frequency: frequency / sampleRate)
            return 20 * log10((after + 1e-5) / (before + 1e-5))
        }
        let own = (1...Self.partialCount).filter { partial in
            !others.contains { other in
                let ratio = Double(partial) * fundamental / PitchName.frequency(for: Double(other.pitch))
                let nearest = max(1, ratio.rounded())
                return nearest <= 10 && abs(ratio / nearest - 1) < 0.03
            }
        }
        guard !own.isEmpty else { return change(1) }
        let changes = own.map(change).sorted()
        let middle = changes.count / 2
        return changes.count.isMultiple(of: 2) ? (changes[middle - 1] + changes[middle]) / 2 : changes[middle]
    }

    /// Amplitude of one frequency (in cycles per sample) in a Hann-windowed slice; silence outside the signal.
    static func level(_ audio: [Float], from start: Int, count: Int, frequency: Double) -> Double {
        let range = max(0, start)..<max(max(0, start), min(audio.count, start + count))
        let step = 2 * Double.pi * frequency
        let hann = 2 * Double.pi / Double(count)
        var re = 0.0, im = 0.0
        audio.withUnsafeBufferPointer { samples in
            for i in range {
                let x = Double(samples[i]) * (0.5 - 0.5 * cos(hann * Double(i - start)))
                re += x * cos(step * Double(i))
                im += x * sin(step * Double(i))
            }
        }
        return 4 * (re * re + im * im).squareRoot() / Double(count)
    }
}
