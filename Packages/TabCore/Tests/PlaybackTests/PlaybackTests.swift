import CoreGraphics
import Foundation
import Testing
import Fingering
import TabCore
@testable import Playback

private func note(_ id: Int, _ start: Double, _ end: Double, pitch: Int = 60, string: Int = 0, fret: Int = 0) -> TimedNote {
    TimedNote(id: id, start: start, end: end, pitch: pitch, velocity: 100, string: string, fret: fret)
}

@Suite struct NoteTimeIndexTests {
    let index = NoteTimeIndex(notes: [
        note(0, 0.0, 1.0),
        note(1, 0.5, 0.7, string: 1),
        note(2, 2.0, 2.1),
        note(3, 1.9, 6.0, string: 5), // long note starting before #2
    ])

    @Test func activeNotesAtTime() {
        #expect(index.active(at: 0.6).map(\.id).sorted() == [0, 1])
        #expect(index.active(at: 0.7).map(\.id) == [0]) // end is exclusive
        #expect(index.active(at: 2.05).map(\.id).sorted() == [2, 3])
        #expect(index.active(at: 5.9).map(\.id) == [3])
        #expect(index.active(at: 6.5).isEmpty)
        #expect(index.active(at: -1).isEmpty)
    }

    @Test func overlappingRangeIncludesLongNotesStartedEarlier() {
        #expect(index.notes(overlapping: 3...4).map(\.id) == [3])
        #expect(index.notes(overlapping: 0.8...1.95).map(\.id).sorted() == [0, 3])
    }

    @Test func nextOnset() {
        #expect(index.nextOnset(after: 0) == 0.5)
        #expect(index.nextOnset(after: 1.9) == 2.0)
        #expect(index.nextOnset(after: 2.0) == nil)
    }

    @Test func buildsFromTablatureWithClampedDurations() {
        let grid = BeatGrid(bpm: 120)
        let tab = Tablature(instrument: Instrument(), grid: grid, events: [
            TabEvent(time: 1, gridIndex: 8, notes: [
                TabNote(note: NoteEvent(start: 1, end: 1.01, pitch: 64), position: .init(string: 0, fret: 0)),
                TabNote(note: NoteEvent(start: 1, end: 20, pitch: 40), position: .init(string: 5, fret: 0)),
            ]),
        ])
        let idx = NoteTimeIndex(tablature: tab, minimumDuration: 0.1, maximumDuration: 3)
        #expect(idx.notes.count == 2)
        let lengths = idx.notes.map { $0.end - $0.start }.sorted()
        #expect(abs(lengths[0] - 0.1) < 1e-9 && abs(lengths[1] - 3) < 1e-9)
        #expect(Set(idx.notes.map(\.id)).count == 2)
    }
}

@Suite struct SynthScoreTests {
    @Test func noteOffsComeBeforeOnsAtTheSameTime() {
        let idx = NoteTimeIndex(notes: [note(0, 0, 1, pitch: 60), note(1, 1, 2, pitch: 60)])
        let events = SynthScore.events(for: idx)
        #expect(events.map(\.isNoteOn) == [true, false, true, false])
        #expect(events.map(\.time) == [0, 1, 1, 2])
    }

    @Test func overlappingSamePitchIsCutAtTheRetrigger() {
        let idx = NoteTimeIndex(notes: [note(0, 0, 3, pitch: 50), note(1, 1, 2, pitch: 50), note(2, 0.5, 0.8, pitch: 55)])
        let events = SynthScore.events(for: idx)
        let offs50 = events.filter { $0.pitch == 50 && !$0.isNoteOn }.map(\.time)
        #expect(offs50 == [1, 2])
        // Every note-on has a matching note-off later or at the same time.
        var open: [Int: Int] = [:]
        for e in events { open[e.pitch, default: 0] += e.isNoteOn ? 1 : -1; #expect(open[e.pitch]! >= 0) }
        #expect(open.values.allSatisfy { $0 == 0 })
    }
}

@Suite struct MixerStateTests {
    func ramp(_ n: Int, _ scale: Float = 1) -> PlaybackTrack {
        PlaybackTrack(left: (0..<n).map { Float($0) * scale }, right: (0..<n).map { -Float($0) * scale })
    }

    @Test func silentWhenPausedAndDoesNotAdvance() {
        var mixer = MixerState(sampleRate: 10)
        mixer.setTrack(.original, ramp(100))
        let out = mixer.render(frameCount: 8)
        #expect(out.left.allSatisfy { $0 == 0 })
        #expect(mixer.position == 0)
    }

    @Test func mixesTracksWithGainAndMute() {
        var mixer = MixerState(sampleRate: 10)
        mixer.setTrack(.original, ramp(100))
        mixer.setTrack(.synth, ramp(100, 10))
        mixer.setTrack(.guitar, ramp(100, 1000))
        mixer.mix[.original] = TrackMix(volume: 0.5)
        mixer.mix[.guitar] = TrackMix(volume: 1, muted: true)
        mixer.isPlaying = true
        mixer.seek(toFrame: 2)
        let out = mixer.render(frameCount: 3)
        let expected: [Float] = [21, 31.5, 42] // 0.5 × original + synth (guitar muted)
        #expect(out.left == expected)
        #expect(out.right == out.left.map { -$0 })
        #expect(mixer.position == 5)
        #expect(abs(mixer.currentTime - 0.5) < 1e-12)
    }

    @Test func shorterTrackPadsWithSilence() {
        var mixer = MixerState(sampleRate: 10)
        mixer.setTrack(.original, ramp(10))
        mixer.setTrack(.synth, ramp(4))
        mixer.isPlaying = true
        mixer.seek(toFrame: 2)
        #expect(mixer.render(frameCount: 4).left == [4, 6, 4, 5]) // synth ends after frame 3
    }

    @Test func loopWrapsSampleAccurately() {
        var mixer = MixerState(sampleRate: 10)
        mixer.setTrack(.original, ramp(100))
        mixer.setLoop(1.0...1.4) // frames 10..<14
        mixer.isPlaying = true
        mixer.seek(toFrame: 12)
        let out = mixer.render(frameCount: 7)
        #expect(out.left == [12, 13, 10, 11, 12, 13, 10])
        #expect(mixer.position == 11)
        #expect(mixer.loopRegion == 1.0...1.4)
    }

    @Test func positionAfterLoopEndPlaysOnNormally() {
        var mixer = MixerState(sampleRate: 10)
        mixer.setTrack(.original, ramp(100))
        mixer.setLoop(1.0...1.4)
        mixer.isPlaying = true
        mixer.seek(toFrame: 20)
        #expect(mixer.render(frameCount: 3).left == [20, 21, 22])
    }

    @Test func stopsAtEnd() {
        var mixer = MixerState(sampleRate: 10)
        mixer.setTrack(.original, ramp(5))
        mixer.isPlaying = true
        mixer.seek(toFrame: 3)
        let out = mixer.render(frameCount: 4)
        #expect(out.left == [3, 4, 0, 0])
        #expect(!mixer.isPlaying)
        #expect(mixer.reachedEnd)
        mixer.seek(toFrame: 0)
        #expect(!mixer.reachedEnd)
    }

    @Test func seekAndLoopAreClampedToLength() {
        var mixer = MixerState(sampleRate: 10)
        mixer.setTrack(.original, ramp(50))
        mixer.seek(to: 99)
        #expect(mixer.position == 50)
        mixer.seek(toFrame: -5)
        #expect(mixer.position == 0)
        mixer.setLoop(4...9)
        #expect(mixer.loopRegion == 4...5)
        mixer.setLoop(7...9)
        #expect(mixer.loopRegion == nil)
        mixer.setDuration(8)
        #expect(mixer.length == 80)
    }

    @Test func loopRegionFromDrag() {
        #expect(LoopRegion.make(from: 5, to: 2, duration: 10) == 2...5)
        #expect(LoopRegion.make(from: 9, to: 12, duration: 10) == 9...10)
        #expect(LoopRegion.make(from: 3, to: 3.1, duration: 10) == nil)
    }
}

@Suite struct TimelineLayoutTests {
    let layout = TimelineLayout(duration: 10, stringCount: 6, pixelsPerSecond: 100, stringSpacing: 20,
                                leadingInset: 30, trailingInset: 50, topInset: 25, bottomInset: 15)

    @Test func geometry() {
        #expect(layout.contentWidth == CGFloat(1080)) // 30 + 10 s × 100 + 50
        #expect(layout.height == CGFloat(140)) // 25 + 5 × 20 + 15
        #expect(layout.x(for: 2.5) == 280)
        #expect(layout.time(forX: 280) == 2.5)
        #expect(layout.time(forX: 0) == 0)
        #expect(layout.time(forX: 5000) == 10)
        #expect(layout.y(forString: 0) == 25)
        #expect(layout.y(forString: 5) == 125)
        #expect(layout.string(forY: 33) == 0)
        #expect(layout.string(forY: 37) == 1)
        #expect(layout.string(forY: 5) == nil)
        #expect(layout.string(forY: 140) == nil)
        #expect(layout.visibleTimeRange(offset: 130, width: 300) == 1.0...4.0)
    }

    @Test func hitTestFindsNoteOnStringAndTime() {
        let index = NoteTimeIndex(notes: [
            note(0, 1.0, 1.5, string: 2), note(1, 1.05, 1.2, string: 3), note(2, 4.0, 4.1, string: 2),
        ])
        #expect(layout.hitTest(CGPoint(x: 133, y: 66), in: index)?.id == 0) // head of note 0 on string 2 (y 65)
        #expect(layout.hitTest(CGPoint(x: 170, y: 64), in: index)?.id == 0) // on its sustain line
        #expect(layout.hitTest(CGPoint(x: 136, y: 86), in: index)?.id == 1)
        #expect(layout.hitTest(CGPoint(x: 300, y: 65), in: index) == nil)
        #expect(layout.hitTest(CGPoint(x: 428, y: 65), in: index)?.id == 2) // short note still has a clickable head
    }

    @Test func gridLinesMarkBars() {
        let grid = BeatGrid(bpm: 120, offset: 0.25, stepsPerBeat: 4, beatsPerMeasure: 4) // beat 0.5 s
        let lines = layout.gridLines(grid, in: 0...3)
        #expect(lines.map(\.time) == [0.25, 0.75, 1.25, 1.75, 2.25, 2.75])
        #expect(lines.map(\.measure) == [1, nil, nil, nil, 2, nil])
    }

    @Test func gridLinesBeforeOffsetAreClippedAtZero() {
        let grid = BeatGrid(bpm: 60, offset: 2.5)
        let lines = layout.gridLines(grid, in: 0...3)
        #expect(lines.map(\.time) == [0.5, 1.5, 2.5])
        #expect(lines.last?.measure == 1)
    }
}

@Suite struct FollowScrollerTests {
    @Test func continuousKeepsPlayheadAtAnchor() {
        let s = FollowScroller(mode: .continuous, anchor: 0.25)
        #expect(s.offset(forPlayheadX: 1000, currentOffset: 0, viewportWidth: 400, contentWidth: 5000) == 900)
        #expect(s.offset(forPlayheadX: 50, currentOffset: 300, viewportWidth: 400, contentWidth: 5000) == 0)
        #expect(s.offset(forPlayheadX: 4990, currentOffset: 0, viewportWidth: 400, contentWidth: 5000) == 4600)
        #expect(s.offset(forPlayheadX: 1000, currentOffset: 900, viewportWidth: 400, contentWidth: 5000) == nil)
    }

    @Test func pagedOnlyMovesWhenPlayheadLeavesView() {
        let s = FollowScroller(mode: .paged)
        #expect(s.offset(forPlayheadX: 200, currentOffset: 0, viewportWidth: 400, contentWidth: 5000) == nil)
        #expect(s.offset(forPlayheadX: 390, currentOffset: 0, viewportWidth: 400, contentWidth: 5000) == 370)
    }
}

@Suite struct TabSynthesizerTests {
    @Test(.enabled(if: FileManager.default.fileExists(atPath: TabSynthesizer.systemSoundBank.path)))
    func rendersNotesWhereTheyAre() throws {
        let index = NoteTimeIndex(notes: [note(0, 0.5, 0.9, pitch: 64), note(1, 1.5, 1.9, pitch: 52)])
        let audio = try TabSynthesizer.render(index, duration: 2.5, sampleRate: 22_050)
        #expect(audio.channelCount == 2)
        #expect(audio.frameCount == Int(2.5 * 22_050))
        func rms(_ from: Double, _ to: Double) -> Float {
            let s = audio.channels[0][Int(from * 22_050)..<Int(to * 22_050)]
            return (s.reduce(0) { $0 + $1 * $1 } / Float(s.count)).squareRoot()
        }
        #expect(rms(0, 0.45) < 1e-4)          // silence before the first note
        #expect(rms(0.55, 0.8) > 0.005)       // first note sounds
        #expect(rms(1.55, 1.8) > 0.005)       // second note sounds
    }

    @Test func emptyScoreWithZeroDurationThrows() {
        #expect(throws: TabCoreError.self) { _ = try TabSynthesizer.render(NoteTimeIndex(notes: []), duration: 0) }
    }
}

@Suite struct PlaybackSessionTests {
    @Test func transportStateWithoutStartingAudio() {
        let session = PlaybackSession(sampleRate: 1000)
        session.setTrack(.original, AudioSignal(mono: [Float](repeating: 0.1, count: 5000), sampleRate: 1000))
        #expect(session.duration == 5)
        session.seek(to: 2)
        #expect(session.currentTime == 2)
        session.setLoop(1...3)
        #expect(session.loop == 1...3)
        session.rate = 0.1
        #expect(session.rate == 0.25)
        session.rate = 0.75
        #expect(session.rate == 0.75)
        #expect(!session.isPlaying)
        #expect(session.hasTrack(.original) && !session.hasTrack(.synth))
    }
}
