import Foundation
import Testing
import os
@testable import VolaireVoice

/// Two streams that arrive like those of a Mac: in pieces, each at its own time.
private struct Streams {
    let played: [Int16], microphone: [Int16]
    /// The room answers after `delay` seconds.
    /// `slow` is by how much the clock of the microphone is behind, in millionths. `changes` gives it another room halfway.
    init(seconds: Double, delay: Double, voice: [Int16] = [], slow: Double = 0, changes: Double? = nil) {
        var state: UInt64 = 7, low = 0.0
        let played = (0..<Int(seconds * 16_000)).map { index -> Int16 in
            state ^= state << 13; state ^= state >> 7; state ^= state << 17
            low += 0.4 * (Double(Int64(bitPattern: state) % 9000) - low)
            return Int16(low * (index / 3200 % 3 == 0 ? 0.1 : 1))
        }
        let room = [(0, 0.5), (90, -0.2), (430, 0.1)]
        microphone = played.indices.map { index in
            let late = (index > played.count / 2 ? changes ?? delay : delay) * 16_000
            // Between two samples of the copy, if the clocks differ.
            let place = Double(index) * (1 + slow / 1e6) - late, whole = Int(place.rounded(.down)), part = place - place.rounded(.down)
            var sum = 0.0
            for (tap, share) in room where whole - tap >= 0 && whole + 1 - tap < played.count {
                sum += share * ((1 - part) * Double(played[whole - tap]) + part * Double(played[whole + 1 - tap]))
            }
            return Int16(sum) + (index < voice.count ? voice[index] : 0)
        }
        self.played = played
    }

    /// `copyTakes` is how long a piece of the copy needs to arrive, and `starts` when the Mac was switched on, so to speak.
    /// `deaf` is when the microphone hands over nothing, `early` how wrong its first time is, and `device` when another loudspeaker takes over.
    func run(late: Double = 0, copyTakes: Double = 0.03, jitter: Double = 0, starts: Double = 5000, loses: Range<Double>? = nil, deaf: Range<Double>? = nil,
             early: Double = 0, slow: Double = 0, device: (at: Double, late: Double)? = nil, filter: EchoFilter = EchoFilter(), learned: ((EchoFilter) -> Void)? = nil) -> [Int16] {
        let out = OSAllocatedUnfairLock(initialState: [Int16]())
        let cleaner = Cleaner(filter) { new in out.withLock { $0 += new } }
        cleaner.plays(true, late: late)
        var events: [(at: Double, run: () -> Void)] = []
        for from in stride(from: 0, to: microphone.count, by: 1600) {
            let piece = Array(microphone[from..<min(from + 1600, microphone.count)]), time = Double(from) / 16_000 * (1 + slow / 1e6), there = time + 0.1
            if let deaf, deaf.contains(time) { continue }
            // Times wobble a little from piece to piece.
            events.append((there, { cleaner.heard(piece, at: starts + time + (from / 1600 % 2 == 0 ? jitter : -jitter) - (from == 0 ? early : 0), now: starts + there) }))
        }
        if let device { events.append((device.at, { cleaner.plays(true, late: device.late) })) }
        for from in stride(from: 0, to: played.count, by: 320) {
            let piece = Array(played[from..<min(from + 320, played.count)]), time = Double(from) / 16_000
            if let loses, loses.contains(time) { continue }
            events.append((time + 0.02 + copyTakes, { cleaner.played(piece, at: starts + time + (from / 320 % 2 == 0 ? jitter : -jitter)) }))
        }
        for event in events.sorted(by: { $0.at < $1.at }) { event.run() }
        learned?(cleaner.learned)
        cleaner.plays(false)
        return out.withLock { $0 }
    }

    /// Decibels less than what the microphone heard.
    func removed(_ out: [Int16], _ range: Range<Double>) -> Double {
        let part = Int(range.lowerBound * 16_000)..<Int(range.upperBound * 16_000)
        return Loudness.of(microphone[part]) - Loudness.of(out[part])
    }
}

@Test func theCopyIsLinedUpWithTheMicrophone() {
    for (delay, late, takes, jitter) in [(0.01, 0.0, 0.03, 0.0), (0.03, 0.025, 0.05, 0.002), (0.2, 0.18, 0.03, 0.0), (0.08, 0.0, 0.1, 0.004)] {
        let streams = Streams(seconds: 6, delay: delay), out = streams.run(late: late, copyTakes: takes, jitter: jitter)
        #expect(out.count == streams.microphone.count)
        #expect(streams.removed(out, 4..<5.8) > 20, "\(delay) \(late) \(takes): \(streams.removed(out, 4..<5.8))")
    }
}

@Test func aCopyThatNeverComesHoldsNothingUp() {
    let streams = Streams(seconds: 2, delay: 0.01)
    let out = streams.run(loses: 0..<10)
    #expect(out.count == streams.microphone.count)
    // Unchanged but for the filter's own delay.
    #expect(Array(out.dropFirst(EchoFilter.delay)) == Array(streams.microphone.dropLast(EchoFilter.delay)))
}

@Test func aGapInTheCopyIsFilledWithSilenceOfTheSameLength() {
    let streams = Streams(seconds: 8, delay: 0.02), out = streams.run(loses: 4..<4.5)
    #expect(streams.removed(out, 3..<3.9) > 20)
    // What it had learned still fits after it.
    #expect(streams.removed(out, 5.5..<7.8) > 20, "\(streams.removed(out, 5.5..<7.8))")
}

@Test func whenNothingPlaysTheMicrophoneDoesNotWait() {
    let out = OSAllocatedUnfairLock(initialState: 0)
    let cleaner = Cleaner { new in out.withLock { $0 += new.count } }
    cleaner.heard([Int16](repeating: 5, count: 320), at: 100, now: 100.02)
    #expect(out.withLock { $0 } == 320)
    cleaner.plays(true)
    cleaner.heard([Int16](repeating: 5, count: 320), at: 100.02, now: 100.04)
    #expect(out.withLock { $0 } == 320)
    cleaner.heard([Int16](repeating: 5, count: 320), at: 100.04, now: 100.16)
    // Seconds are not exact to the sample.
    #expect(abs(out.withLock { $0 } - 640) <= 1)
    // Another microphone, or the Mac slept: it goes on from there.
    cleaner.heard([Int16](repeating: 5, count: 320), at: 900, now: 900.02)
    cleaner.plays(false)
    #expect(abs(out.withLock { $0 } - 960) <= 1)
}

@Test func aLostPieceOfTheMicrophoneIsNotForeverAnEchoTooEarly() {
    let streams = Streams(seconds: 8, delay: 0.02), out = streams.run(deaf: 3..<3.05)
    // Silence of the same length stands in for it, so everything after it is where it was.
    #expect(out.count == streams.microphone.count)
    #expect(streams.removed(out, 3.5..<7.8) > 20, "\(streams.removed(out, 3.5..<7.8))")
}

@Test(arguments: [0.06, -0.06]) func aWrongFirstTimeIsPutRight(_ early: Double) {
    let streams = Streams(seconds: 8, delay: 0.02), out = streams.run(early: early)
    // The count can start late or early by that much, so only the loudness is compared.
    let end = 3 * 16_000
    let removed = Loudness.of(streams.microphone.suffix(end)) - Loudness.of(out.suffix(end))
    #expect(removed > 20, "\(removed)")
}

/// Clocks differ by up to a hundred millionths. After a few minutes, the echo would come before its copy.
@Test(arguments: [150.0, -150]) func twoClocksMayDriftForALongTime(_ slow: Double) {
    let streams = Streams(seconds: 60, delay: 0.004, slow: slow), out = streams.run(slow: slow)
    // By the end that is nine thousandths of a second, more than twice as long as the echo takes.
    let removed = streams.removed(out, 50..<59)
    #expect(removed > 15, "\(removed), before \(streams.removed(out, 10..<20))")
}

@Test func anotherLoudspeakerIsNoticed() {
    // Bluetooth headphones on the table are put away, and the Mac plays by itself.
    let streams = Streams(seconds: 12, delay: 0.2, changes: 0.015), out = streams.run(late: 0.18, device: (6.4, 0.01))
    #expect(streams.removed(out, 4..<5.9) > 20)
    #expect(streams.removed(out, 9..<11.8) > 20, "\(streams.removed(out, 9..<11.8))")
}

@Test func theNextMicrophoneKnowsTheRoomButNotTheSound() {
    let streams = Streams(seconds: 6, delay: 0.02)
    var known = EchoFilter()
    _ = streams.run(learned: { known = $0 })
    // Nothing of the old sound comes out into a silence.
    var silent = known
    let quiet = silent.clean([Int16](repeating: 0, count: 16_000), played: [Int16](repeating: 0, count: 16_000))
    #expect(quiet.allSatisfy { $0 == 0 })
    // And it works from the start.
    let fresh = streams.removed(streams.run(), 0.1..<0.4), out = streams.removed(streams.run(filter: known), 0.1..<0.4)
    #expect(out > 15 && out > fresh + 5, "\(out), without it \(fresh)")
}

@Test func aTimeThatIsNoNumberDoesNoHarm() {
    let out = OSAllocatedUnfairLock(initialState: 0)
    let cleaner = Cleaner { new in out.withLock { $0 += new.count } }
    cleaner.plays(true)
    cleaner.played([Int16](repeating: 5, count: 320), at: .nan)
    cleaner.heard([Int16](repeating: 5, count: 320), at: .infinity, now: 100)
    cleaner.plays(false)
    #expect(out.withLock { $0 } == 320)
}

/// The service of macOS that hands Volaire what the Mac plays looks like an app that records. It passed for a call.
@Test func onlyWhileVolaireListensToTheMacIsItsServiceNoCall() {
    let service = "com.apple.replayd", now = Date()
    #expect(!OtherSound.isOurs(service, now: now + 60))
    Playback.listens(for: 3)
    #expect(OtherSound.isOurs(service, now: now + 1) && !OtherSound.isOurs(service, now: now + 9) && !OtherSound.isOurs("us.zoom.xos", now: now + 1))
}
