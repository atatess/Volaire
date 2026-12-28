import Accelerate
import Testing
@testable import VolaireVoice

/// The same numbers each time.
private struct Dice: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return state
    }
}

/// Sound and rooms that are only numbers, all at 16 kHz.
private enum Made {
    /// Bursts of noise with short pauses, as in speech.
    static func speech(_ seconds: Double, loudness: Float, seed: UInt64) -> [Float] {
        var dice = Dice(state: seed), low: Float = 0, size: Float = 0, target: Float = 0
        return (0..<Int(seconds * 16_000)).map { index in
            if index % 1600 == 0 { target = index % 4800 == 0 || Bool.random(using: &dice) ? 1 : 0 }
            size += 0.004 * (target - size)
            low += 0.5 * (Float.random(in: -1...1, using: &dice) - low)
            return low * size * loudness
        }
    }

    /// The way from the loudspeaker to the microphone: the direct sound, then a tail that dies away.
    static func room(_ seed: UInt64, delay: Int = 200) -> [Float] {
        var dice = Dice(state: seed)
        return [Float](repeating: 0, count: delay) + [0.5] + (1..<2000).map { 0.12 * Float.random(in: -1...1, using: &dice) * exp(-Float($0) / 350) }
    }

    static func echo(_ sound: [Float], in room: [Float]) -> [Float] {
        let before = [Float](repeating: 0, count: room.count - 1) + sound
        var out = [Float](repeating: 0, count: sound.count)
        room.withUnsafeBufferPointer { room in
            vDSP_conv(before, 1, room.baseAddress! + room.count - 1, -1, &out, 1, vDSP_Length(out.count), vDSP_Length(room.count))
        }
        return out
    }

    static func samples(_ sound: [Float]) -> [Int16] { sound.map { Int16(max(-32_768, min(32_767, $0.rounded()))) } }
}

private func clean(_ filter: inout EchoFilter, _ microphone: [Int16], _ played: [Int16], pieces: [Int] = [800]) -> [Int16] {
    var out: [Int16] = [], from = 0, turn = 0
    while from < microphone.count {
        let to = min(from + pieces[turn % pieces.count], microphone.count)
        out += filter.clean(Array(microphone[from..<to]), played: Array(played[from..<to]))
        (from, turn) = (to, turn + 1)
    }
    return out
}

/// How many decibels less of `echo` is left between two moments. The user's voice does not count as echo.
private func removed(_ echo: [Float], _ out: [Int16], voice: [Float]? = nil, from: Double, to: Double, delay: Int = EchoFilter.delay) -> Float {
    let part = Int(from * 16_000)..<Int(to * 16_000)
    let left = part.map { Float(out[$0 + delay]) - (voice?[$0] ?? 0) }
    return 10 * log10(vDSP.meanSquare(echo[part]) / max(vDSP.meanSquare(left), 0.01))
}

@Test func theMacsOwnSoundIsRemoved() {
    let played = Made.speech(8, loudness: 12_000, seed: 1), echo = Made.echo(played, in: Made.room(2))
    var filter = EchoFilter()
    let out = clean(&filter, Made.samples(echo), Made.samples(played))
    #expect(out.count == played.count)
    #expect(removed(echo, out, from: 1, to: 2) > 15)
    #expect(removed(echo, out, from: 4, to: 7.9) > 30)
    #expect(filter.removed > 20, "\(filter.removed)")
    #expect(filter.isWorking)
}

@Test func theUsersVoiceIsKept() {
    let played = Made.speech(10, loudness: 12_000, seed: 1), echo = Made.echo(played, in: Made.room(2))
    for loudness: Float in [2_000, 6_000, 15_000] {
        var voice = Made.speech(10, loudness: loudness, seed: 3)
        for index in voice.indices where index < 4 * 16_000 || index >= 8 * 16_000 { voice[index] = 0 }
        var filter = EchoFilter()
        let out = clean(&filter, Made.samples(vDSP.add(echo, voice)), Made.samples(played))
        // Everything that is not the voice, so a voice that was damaged counts as well.
        let part = 5 * 16_000..<8 * 16_000
        let wrong = part.map { Float(out[$0 + EchoFilter.delay]) - voice[$0] }
        let kept = 10 * log10(vDSP.meanSquare(voice[part]) / vDSP.meanSquare(wrong))
        #expect(kept > (loudness < 5_000 ? 6 : 12), "\(loudness): \(kept)")
        // It has not lost what it knew.
        #expect(removed(echo, out, voice: voice, from: 8.5, to: 9.9) > 22, "\(loudness)")
        #expect(filter.isWorking)
    }
}

@Test func withoutSoundNothingChanges() {
    let voice = Made.samples(Made.speech(3, loudness: 20_000, seed: 4))
    var filter = EchoFilter()
    let out = clean(&filter, voice, [Int16](repeating: 0, count: voice.count))
    #expect(Array(out.dropFirst(EchoFilter.delay)) == Array(voice.dropLast(EchoFilter.delay)))
    #expect(out.prefix(EchoFilter.delay).allSatisfy { $0 == 0 })
    #expect(filter.isWorking)
    #expect(filter.removed == 0)
}

@Test func headphonesLeaveTheMicrophoneAlone() {
    let played = Made.samples(Made.speech(8, loudness: 12_000, seed: 1)), voice = Made.speech(8, loudness: 6_000, seed: 5)
    var dice = Dice(state: 6)
    let microphone = Made.samples(voice.map { $0 + Float.random(in: -15...15, using: &dice) })
    var filter = EchoFilter()
    let out = clean(&filter, microphone, played)
    let wrong = zip(out.dropFirst(EchoFilter.delay), microphone).map { Float($0) - Float($1) }
    #expect(10 * log10(vDSP.meanSquare(voice) / max(vDSP.meanSquare(wrong), 0.01)) > 40)
}

@Test func theCopyCanBeEarlyOrLate() {
    let played = Made.speech(8, loudness: 12_000, seed: 1)
    for delay in [0, 800, 1600] {
        let echo = Made.echo(played, in: Made.room(2, delay: delay))
        var filter = EchoFilter()
        let out = clean(&filter, Made.samples(echo), Made.samples(played))
        #expect(removed(echo, out, from: 5, to: 7.9) > 25, "\(delay)")
    }
    // The echo is there 100 ms before its copy. Only a microphone that is held back can wait for it.
    let echo = Array(Made.echo(played, in: Made.room(2, delay: 0)).dropFirst(1600)) + [Float](repeating: 0, count: 1600)
    var filter = EchoFilter(lead: 1600)
    let out = clean(&filter, Made.samples(echo), Made.samples(played))
    #expect(removed(echo, out, from: 5, to: 7.7, delay: EchoFilter.delay + 1600) > 25)
    var without = EchoFilter()
    _ = clean(&without, Made.samples(echo), Made.samples(played))
    #expect(!without.isWorking)
}

@Test func piecesOfAnyLengthGiveTheSame() {
    let played = Made.speech(2, loudness: 12_000, seed: 1), echo = Made.samples(Made.echo(played, in: Made.room(2)))
    let copy = Made.samples(played)
    var whole = EchoFilter()
    let expected = clean(&whole, echo, copy, pieces: [echo.count])
    for pieces in [[1, 7, 127, 128, 129, 1000], [320], [3000, 5]] {
        var filter = EchoFilter()
        #expect(clean(&filter, echo, copy, pieces: pieces) == expected, "\(pieces)")
    }
    var filter = EchoFilter()
    #expect(filter.clean([], played: []).isEmpty)
    // A copy that is too short counts as silence.
    #expect(filter.clean([1, 2, 3], played: [1]).count == 3)
}

@Test func theLoudestSoundDoesNoHarm() {
    let count = 2 * 16_000
    let square = (0..<count).map { Int16($0 / 40 % 2 == 0 ? 32_767 : -32_768) }
    let played = Made.speech(8, loudness: 12_000, seed: 1), echo = Made.echo(played, in: Made.room(2))
    var filter = EchoFilter()
    // Both at their limits, then one against the other, then as if nothing had happened.
    #expect(clean(&filter, square, square).count == count)
    #expect(clean(&filter, square, square.map { ~$0 }).count == count)
    _ = clean(&filter, square, [Int16](repeating: 0, count: count))
    #expect(filter.removed.isFinite)
    let out = clean(&filter, Made.samples(echo), Made.samples(played))
    #expect(removed(echo, out, from: 6, to: 7.9) > 20)
}

@Test func aMovedMicrophoneIsLearnedAgain() {
    let played = Made.speech(12, loudness: 12_000, seed: 1), change = 5 * 16_000
    let echo = Array(Made.echo(played, in: Made.room(2)).prefix(change) + Made.echo(played, in: Made.room(9, delay: 260)).dropFirst(change))
    var filter = EchoFilter()
    let out = clean(&filter, Made.samples(echo), Made.samples(played))
    #expect(removed(echo, out, from: 4, to: 4.9) > 25)
    #expect(removed(echo, out, from: 7, to: 8) > 12)
    #expect(removed(echo, out, from: 10, to: 11.9) > 25)
}

@Test func anotherVolumeIsNoticedAtOnce() {
    let played = Made.speech(8, loudness: 12_000, seed: 1)
    for factor: Float in [0.3, 2.5] {
        var echo = Made.echo(played, in: Made.room(2))
        for index in 5 * 16_000..<echo.count { echo[index] *= factor }
        var filter = EchoFilter()
        let out = clean(&filter, Made.samples(echo), Made.samples(played))
        #expect(removed(echo, out, from: 5.5, to: 7.9) > 22, "\(factor)")
    }
}

@Test func twoClocksCanDriftApart() {
    let played = Made.speech(12, loudness: 12_000, seed: 1), plain = Made.echo(played, in: Made.room(2, delay: 400))
    for parts in [100e-6, -100e-6] {
        // Straight lines between samples are good enough for a sound with little treble.
        let echo = plain.indices.map { index -> Float in
            let at = Double(index) * (1 + parts), low = Int(at), part = Float(at - Double(low))
            return low + 1 < plain.count ? plain[low] * (1 - part) + plain[low + 1] * part : 0
        }
        var filter = EchoFilter()
        let out = clean(&filter, Made.samples(echo), Made.samples(played))
        #expect(removed(echo, out, from: 9, to: 11.8) > 18, "\(parts)")
    }
}

@Test func aPauseIsNotForgotten() {
    var played = Made.speech(11, loudness: 12_000, seed: 1)
    for index in 5 * 16_000..<8 * 16_000 { played[index] = 0 }
    let echo = Made.echo(played, in: Made.room(2))
    var filter = EchoFilter()
    let out = clean(&filter, Made.samples(echo), Made.samples(played))
    #expect(removed(echo, out, from: 8, to: 8.5) > 20)
}
