import Accelerate

/// Removes the Mac's own sound from the microphone, given a copy of what is played.
/// Noise and loudness stay as they are, because speech recognition suffers when they are changed.
///
/// It learns how the room turns the copy into what the microphone hears. The learning is a Kalman filter in the
/// frequency domain, so a voice counts as doubt and slows it down instead of spoiling it. Two of them learn side by side:
/// a careful one that is heard, and a quick one that takes over after a change of the room.
public struct EchoFilter: Sendable {
    /// Samples that go in before the first one comes out: 16 ms.
    public static let delay = 2 * block

    /// How many decibels of the played sound were lately removed. 0 when nothing is played or nothing is learned yet.
    /// `soften` takes away a little more, which is not counted.
    public private(set) var removed = 0.0
    /// Whether what is left can be taken for the user's voice. Also true when the microphone hears nothing of what is played.
    public var isWorking: Bool { !isPlaying || (isTrusted ? removed >= 10 : left < Self.unheard) }

    /// Sound that comes up to `lead` samples before its copy can be removed as well. The microphone is held back for as long.
    public init(lead: Int = 0) {
        memory = [Float](repeating: 0, count: Place.end)
        for path in [careful, quick] { for index in 0..<Self.parts * Self.block { memory[path.doubt + index] = Self.unknown } }
        for index in 0..<Self.block { memory[Place.leak + index] = Self.mostLeak }
        heard = [Float](repeating: 0, count: max(lead, 0))
        ready = [Int16](repeating: 0, count: Self.block)
    }

    /// Both at 16 kHz. Pieces can have any length, and as many samples come back as go in.
    public mutating func clean(_ microphone: [Int16], played: [Int16]) -> [Int16] {
        heard += microphone.lazy.map(Float.init)
        copy += played.prefix(microphone.count).lazy.map(Float.init)
        if played.count < microphone.count { copy += repeatElement(0, count: microphone.count - played.count) }
        // Taken out while it is worked on, so it is never copied.
        var memory: [Float] = []
        swap(&memory, &self.memory)
        var done = 0
        while copy.count - done >= Self.block {
            let from = done..<done + Self.block
            memory.withUnsafeMutableBufferPointer { memory in
                heard.withUnsafeBufferPointer { (memory.baseAddress! + Place.mic).update(from: $0.baseAddress! + from.lowerBound, count: Self.block) }
                copy.withUnsafeBufferPointer { (memory.baseAddress! + Place.new).update(from: $0.baseAddress! + from.lowerBound, count: Self.block) }
                advance(memory.baseAddress!)
                let out = memory.baseAddress! + Place.out
                ready += (0..<Self.block).lazy.map { Int16(max(-32768, min(32767, out[$0].rounded()))) }
            }
            done = from.upperBound
        }
        swap(&memory, &self.memory)
        heard.removeFirst(done)
        copy.removeFirst(done)
        defer { ready.removeFirst(microphone.count) }
        return Array(ready.prefix(microphone.count))
    }

    /// The echo comes later from now on, by so many samples, because the copy was moved. Less than nothing means earlier.
    mutating func expect(later samples: Float) { owed += samples }

    /// Only what was learned, and nothing of the sound it was learned from.
    func rested(later samples: Float = 0) -> EchoFilter {
        var new = EchoFilter()
        for known in [careful.room..<careful.noise + Self.block, quick.room..<quick.noise + Self.block, Place.leak..<Place.leak + Self.block] {
            new.memory.replaceSubrange(known, with: memory[known])
        }
        (new.trust, new.isTrusted, new.drift, new.loudest, new.left, new.share) = (trust, isTrusted, drift, loudest, left, share)
        new.owed = owed + samples
        return new
    }

    // MARK: Sizes

    private static let block = 128
    private static let frame = 2 * block
    /// 320 ms: a tail of 220 ms, after a delay of up to 100 ms.
    private static let parts = 40
    /// Older blocks that are learned from once more.
    private static let spare = 8
    private static let slots = parts + spare
    /// How far off a part of the room can be before anything is known about it.
    private static let unknown: Float = 0.1
    private static let mostLeak: Float = 0.3
    /// Power of a sound that no recogniser makes words of, about -62 dB.
    private static let unheard = 700.0

    /// Where everything is in `memory`. A spectrum has its real parts first. The first imaginary one holds the highest frequency.
    private enum Place {
        static let block = EchoFilter.block, frame = EchoFilter.frame, slots = EchoFilter.slots
        static let mic = 0, new = mic + block, out = new + block
        /// The copy: its last two blocks, then the spectra and their powers, one for each slot.
        static let recent = out + block, copy = recent + frame, power = copy + slots * frame
        static let mics = power + slots * block
        static let careful = mics + slots * block, quick = careful + Path.size
        static let turn = quick + Path.size, moved = turn + frame
        static let one = moved + EchoFilter.parts * frame, two = one + frame, three = two + frame, step = three + frame
        /// For what is left of the echo.
        static let window = step + block, lastVoice = window + frame, lastEcho = lastVoice + block, tail = lastEcho + block
        static let voicePower = tail + block, echoPower = voicePower + block, leak = echoPower + block, gain = leak + block
        static let end = gain + block
    }

    /// What one filter knows of the room.
    private struct Path {
        static let size = EchoFilter.parts * (EchoFilter.frame + EchoFilter.block) + EchoFilter.block + 2 * EchoFilter.frame
        let room: Int
        /// How far off `room` can be, squared.
        var doubt: Int { room + EchoFilter.parts * EchoFilter.frame }
        var noise: Int { doubt + EchoFilter.parts * EchoFilter.block }
        /// The echo as it expects it. Only the second half counts.
        var echo: Int { noise + EchoFilter.block }
        /// The microphone without it, after a block of zeros.
        var rest: Int { echo + EchoFilter.frame }
        /// How much of the room stays the same from one block to the next.
        let keeps: Float
        /// Power of what is left, over a tenth and over half a second.
        var soon: Float = 0, late: Float = 0

        init(_ place: Int, keeps: Float) { (room, self.keeps) = (place, keeps) }
    }

    // MARK: State

    private typealias Floats = UnsafeMutablePointer<Float>
    private var memory: [Float]
    private var heard: [Float], copy: [Float] = [], ready: [Int16]
    private var careful = Path(Place.careful, keeps: 0.9995), quick = Path(Place.quick, keeps: 0.99)
    /// The slot of the newest block. Older ones follow.
    private var head = 0
    private var blocks = 0
    /// Blocks since something was played.
    private var silent = Self.slots
    /// How much later the echo comes with each block, in samples, because two clocks never run alike.
    private var drift: Float = 0
    /// Samples by which the copy was moved, and what is known of the room not yet.
    private var owed: Float = 0
    private var late = (sum: Float(0), of: Float(0))
    private var level = (both: Float(0), echo: Float(0), all: Float(0))
    /// Whether the expected echo is in the microphone at all.
    private var trust = (sum: Float(0), of: Float(0))
    private var isTrusted = false
    private var playing: Float = 0, loudest: Float = 0, loud = 0
    /// The quietest that the rest lately was while something played, and the same as a share of the echo.
    private var left = 1e6, share = 1.0
    private var restPower: Float = 0, echoPower: Float = 0
    private var isPlaying: Bool { silent < Self.slots }

    // MARK: One block

    private mutating func advance(_ m: Floats) {
        let n = Self.block, mic = m + Place.mic, new = m + Place.new
        blocks &+= 1
        silent = vDSP.maximumMagnitude(UnsafeBufferPointer(start: new, count: n)) > 0 ? 0 : min(silent + 1, Self.slots)
        head = (head + Self.slots - 1) % Self.slots
        let recent = m + Place.recent
        recent.update(from: recent + n, count: n)
        (recent + n).update(from: new, count: n)
        (m + Place.mics + head * n).update(from: mic, count: n)
        let spectrum = m + Place.copy + head * Self.frame
        Fourier.forward(recent, spectrum)
        var parts = Fourier.split(spectrum)
        vDSP_zvmags(&parts, 1, m + Place.power + head * n, 1, vDSP_Length(n))
        guard isPlaying else {
            // Nothing played can still be heard. What is known of the room waits for the next sound.
            (removed, loud) = (0, 0)
            turn(m, by: drift + settle())
            (m + careful.rest + n).update(from: mic, count: n)
            vDSP_vclr(m + careful.echo, 1, vDSP_Length(Self.frame))
            return soften(m, wasTrusted: false, isTrusted: false)
        }
        for path in [careful, quick] { listen(m, path, mic) }
        let was = isTrusted
        judge(m)
        compare(m)
        soften(m, wasTrusted: was, isTrusted: isTrusted)
        adjustLevel(m)
        let shift = follow(m)
        turn(m, by: shift + settle())
        learn(m, careful, again: false)
        learn(m, quick, again: false)
        // The quick one hears older blocks twice more. That is worth as much as twice the time.
        let newest = head
        for round in 0..<2 {
            let back = 1 + (blocks &* 7 &+ round * 13) % (Self.spare - 1)
            head = (newest + back) % Self.slots
            listen(m, quick, m + Place.mics + head * n)
            learn(m, quick, again: true)
        }
        head = newest
        if !(careful.late.isFinite && quick.late.isFinite && drift.isFinite) { forget(m) }
    }

    /// What this path expects to hear, and what is left without it.
    private func listen(_ m: Floats, _ path: Path, _ mic: Floats) {
        let sum = m + Place.one, n = Self.block
        vDSP_vclr(sum, 1, vDSP_Length(Self.frame))
        var low: Float = 0, high: Float = 0
        for part in 0..<Self.parts {
            let copy = m + Place.copy + (head + part) % Self.slots * Self.frame, room = m + path.room + part * Self.frame
            low += copy[0] * room[0]
            high += copy[n] * room[n]
            var a = Fourier.split(copy), b = Fourier.split(room), c = Fourier.split(sum)
            vDSP_zvma(&a, 1, &b, 1, &c, 1, &c, 1, vDSP_Length(n))
        }
        (sum[0], sum[n]) = (low, high)
        Fourier.inverse(sum, m + path.echo)
        vDSP_vclr(m + path.rest, 1, vDSP_Length(n))
        vDSP_vsub(m + path.echo + n, 1, mic, 1, m + path.rest + n, 1, vDSP_Length(n))
    }

    private func learn(_ m: Floats, _ path: Path, again: Bool) {
        let n = Self.block, length = vDSP_Length(n)
        let rest = m + Place.one, change = m + Place.two, time = m + Place.three, step = m + Place.step
        Fourier.forward(m + path.rest, rest)
        var from = Fourier.split(rest)
        let noise = m + path.noise, near = time + 2, around = change
        vDSP_vclr(time, 1, length + 4)
        vDSP_zvmags(&from, 1, near, 1, length)
        // Each frequency with its neighbours.
        vDSP_vswsum(time, 1, around, 1, length, 5)
        var fifth: Float = 0.2, tenth: Float = 0.1, twice: Float = 2, one: Float = 1
        vDSP_vsmul(around, 1, &fifth, around, 1, length)
        vDSP_vintb(noise, 1, near, 1, &tenth, noise, 1, length)
        // A voice that starts must count at once.
        vDSP_vmax(noise, 1, around, 1, around, 1, length)
        vDSP_vsma(around, 1, &twice, &one, 0, step, 1, length)
        for part in 0..<Self.parts {
            vDSP_vma(m + path.doubt + part * n, 1, m + Place.power + (head + part) % Self.slots * n, 1, step, 1, step, 1, length)
        }
        vDSP_svdiv(&one, step, 1, step, 1, length)
        var keep = again ? 1 : path.keeps * path.keeps, fresh = 1 - keep, less = -0.5 * keep
        for part in 0..<Self.parts {
            let slot = (head + part) % Self.slots, room = m + path.room + part * Self.frame, doubt = m + path.doubt + part * n
            let copy = m + Place.copy + slot * Self.frame
            var a = Fourier.split(copy), b = Fourier.split(change), c = Fourier.split(room)
            vDSP_zvmul(&a, 1, &from, 1, &b, 1, length, -1)
            (change[0], change[n]) = (copy[0] * rest[0], copy[n] * rest[n])
            let gain = time, used = time + n
            vDSP_vmul(doubt, 1, step, 1, gain, 1, length)
            vDSP_vmul(change, 1, gain, 1, change, 1, length)
            vDSP_vmul(change + n, 1, gain, 1, change + n, 1, length)
            vDSP_vmul(gain, 1, m + Place.power + slot * n, 1, used, 1, length)
            vDSP_vmul(used, 1, doubt, 1, used, 1, length)
            vDSP_vsmsma(doubt, 1, &keep, used, 1, &less, doubt, 1, length)
            // The second half is the start of the block wrapped around, not the room.
            Fourier.inverse(change, time)
            vDSP_vclr(time + n, 1, length)
            Fourier.forward(time, change)
            vDSP_vadd(room, 1, change, 1, room, 1, vDSP_Length(Self.frame))
            guard !again else { continue }
            vDSP_zvmags(&c, 1, time, 1, length)
            // Never quite sure, or a room without any echo so far would stay one.
            var least: Float = 1e-4
            vDSP_vsadd(time, 1, &least, time, 1, length)
            vDSP_vsma(time, 1, &fresh, doubt, 1, doubt, 1, length)
        }
    }

    /// The one that does better for a while hands its knowledge to the other.
    private mutating func compare(_ m: Floats) {
        func power(_ path: Path) -> Float { vDSP.meanSquare(UnsafeBufferPointer(start: m + path.rest + Self.block, count: Self.block)) }
        func note(_ path: inout Path) { let new = power(path); path.soon += 0.1 * (new - path.soon); path.late += 0.02 * (new - path.late) }
        note(&careful)
        note(&quick)
        let room = Self.parts * Self.frame, both = 2 * Self.frame
        func give(_ from: Path, _ to: inout Path) {
            (m + to.room).update(from: m + from.room, count: room)
            (m + to.echo).update(from: m + from.echo, count: both)
            (to.soon, to.late) = (from.soon, from.late)
        }
        if quick.soon < 0.8 * careful.soon, quick.late < 0.8 * careful.late {
            give(quick, &careful)
            (m + careful.doubt).update(from: m + quick.doubt, count: Self.parts * Self.block)
        } else if careful.soon < 0.8 * quick.soon, careful.late < 0.8 * quick.late { give(careful, &quick) }
    }

    /// With headphones the microphone hears nothing of the copy, and whatever was learned is chance. Then it is left alone.
    private mutating func judge(_ m: Floats) {
        let n = Self.block, echo = UnsafeBufferPointer(start: m + careful.echo + n, count: n), rest = UnsafeBufferPointer(start: m + careful.rest + n, count: n)
        let echoes = vDSP.meanSquare(echo), rests = vDSP.meanSquare(rest), both = vDSP.dot(echo, rest) / Float(n)
        level = (0.9 * level.both + 0.1 * (both + echoes), 0.9 * level.echo + 0.1 * echoes, 0.9 * level.all + 0.1 * (rests + 2 * both + echoes))
        // Quiet moments say more than those with a voice in them.
        let weight = 1 / (rests + 2 * both + 2 * echoes + 100)
        trust = (0.99 * trust.sum + 0.01 * weight * (both + echoes), 0.99 * trust.of + 0.01 * weight * echoes)
        // An expected echo that is there makes this one. Below a half, taking it away adds more than it removes.
        let real = trust.of > 1e-7 ? trust.sum / trust.of : 0
        isTrusted = real > (isTrusted ? 0.5 : 0.7)

        playing += 0.1 * (vDSP.meanSquare(UnsafeBufferPointer(start: m + Place.new, count: n)) - playing)
        loudest = max(playing, loudest * 0.999)
        restPower += 0.1 * (rests - restPower)
        echoPower += 0.1 * (echoes - echoPower)
        // The echo of a loud moment can take a tenth of a second.
        loud = playing > max(0.1 * loudest, 10_000) ? loud + 1 : 0
        // The user's voice only ever adds to the rest, so the lowest value tells what is left of the echo.
        func lowest(_ old: Double, _ new: Double) -> Double { new < old ? old + 0.1 * (new - old) : min(old * 1.004, new) }
        if loud > 25 { left = lowest(left, Double(restPower)) }
        if !isTrusted { share = 1 } else if echoPower > 100 { share = min(lowest(share, Double(restPower / echoPower)), 1) }
        // A voice says nothing about the expected echo. One that no longer fits does, long before the lowest value has risen.
        removed = max(0, -10 * log10(max(share, Double((1 - real) * (1 - real)))))
    }

    /// The volume was changed: the same room, only louder or quieter. That needs no learning.
    private mutating func adjustLevel(_ m: Floats) {
        guard level.echo > 100, level.both > 0 else { return }
        var factor = min(level.both / level.echo, 8)
        let now = level.all - 2 * level.both + level.echo, then = level.all - level.both * level.both / level.echo
        guard then < 0.4 * now, factor < 0.85 || factor > 1.18 else { return }
        for path in [careful, quick] { vDSP_vsmul(m + path.room, 1, &factor, m + path.room, 1, vDSP_Length(Self.parts * Self.frame)) }
        level.both *= factor
        level.echo *= factor * factor
        for power in [\EchoFilter.careful.soon, \.careful.late, \.quick.soon, \.quick.late] { self[keyPath: power] = then }
    }

    // MARK: Two clocks

    /// Compares the rest with the slope of the expected echo. If they are alike, the echo comes later than expected.
    private mutating func follow(_ m: Floats) -> Float {
        guard isTrusted else { late = (0, 0); return drift }
        let echo = m + careful.echo, rest = m + careful.rest
        var sum: Float = 0, slopes: Float = 0, rests: Float = 0
        for index in Self.block + 1..<Self.frame - 1 {
            let slope = (echo[index + 1] - echo[index - 1]) / 2
            sum -= rest[index] * slope
            slopes += slope * slope
            rests += rest[index] * rest[index]
        }
        late = (0.9 * late.sum + 0.1 * sum, 0.9 * late.of + 0.1 * (slopes + 0.05 * rests + 1000))
        let off = max(-0.5, min(0.5, late.sum / late.of))
        // A little more than 100 ppm either way.
        drift = max(-0.025, min(0.025, drift + 1e-4 * off))
        return drift + 0.02 * off
    }

    /// At most one sample at a time. More would push parts of the room out of their place.
    private mutating func settle() -> Float {
        let now = max(-1, min(1, owed))
        owed -= now
        return now
    }

    /// Moves everything known of the room by a part of a sample.
    private func turn(_ m: Floats, by shift: Float) {
        guard shift != 0 else { return }
        let n = Self.block, length = vDSP_Length(n), turn = m + Place.turn
        for index in 0..<n {
            let angle = -Float.pi * Float(index) / Float(n) * shift
            (turn[index], turn[n + index]) = (cosf(angle), sinf(angle))
        }
        let high = cosf(.pi * shift)
        for path in [careful, quick] {
            for part in 0..<Self.parts {
                let room = m + path.room + part * Self.frame, low = room[0], top = room[n] * high
                var a = Fourier.split(turn), b = Fourier.split(room)
                vDSP_zvmul(&a, 1, &b, 1, &b, 1, length, 1)
                (room[0], room[n]) = (low, top)
            }
            guard blocks % 16 == 0 else { continue }
            // Some of it has moved out of its part by now and belongs to the next one or the one before.
            let moved = m + Place.moved, time = m + Place.one, half = n / 2
            for part in 0..<Self.parts {
                time.update(from: m + path.room + part * Self.frame, count: Self.frame)
                Fourier.inverse(time, moved + part * Self.frame)
            }
            for part in 0..<Self.parts {
                let own = moved + part * Self.frame
                time.update(from: own, count: n)
                vDSP_vclr(time + n, 1, length)
                if part > 0 { vDSP_vadd(time, 1, own - n, 1, time, 1, vDSP_Length(half)) }
                if part < Self.parts - 1 { vDSP_vadd(time + half, 1, own + Self.frame + n + half, 1, time + half, 1, vDSP_Length(half)) }
                Fourier.forward(time, m + path.room + part * Self.frame)
            }
        }
    }

    // MARK: What is left

    /// Turns down the frequencies where only a remainder of the echo is left, such as the rattle of a small loudspeaker.
    private mutating func soften(_ m: Floats, wasTrusted: Bool, isTrusted: Bool) {
        let n = Self.block, length = vDSP_Length(n), mic = m + Place.mic
        let voice = m + Place.one, echo = m + Place.two, window = m + Place.window, gain = m + Place.gain
        if window[n] == 0 { for index in 0..<Self.frame { window[index] = sinf(.pi * (Float(index) + 0.5) / Float(Self.frame)) } }
        let expected = m + careful.echo + n
        voice.update(from: m + Place.lastVoice, count: n)
        echo.update(from: m + Place.lastEcho, count: n)
        for index in 0..<n {
            // Fades in or out over a block, so nothing clicks.
            let step = Float(index) / Float(n), amount: Float = wasTrusted == isTrusted ? (isTrusted ? 1 : 0) : isTrusted ? step : 1 - step
            echo[n + index] = amount * expected[index]
            voice[n + index] = mic[index] - echo[n + index]
        }
        (m + Place.lastVoice).update(from: voice + n, count: n)
        (m + Place.lastEcho).update(from: echo + n, count: n)
        for sound in [voice, echo] { vDSP_vmul(sound, 1, window, 1, sound, 1, vDSP_Length(Self.frame)) }
        let time = m + Place.three
        Fourier.forward(echo, time)
        var a = Fourier.split(time)
        vDSP_zvmags(&a, 1, echo, 1, length)
        Fourier.forward(voice, time)
        vDSP_zvmags(&a, 1, voice, 1, length)
        let voices = m + Place.voicePower, echoes = m + Place.echoPower, leak = m + Place.leak
        var changes = false
        for index in 0..<n {
            voices[index] = 0.6 * voices[index] + 0.4 * voice[index]
            echoes[index] = 0.6 * echoes[index] + 0.4 * echo[index]
            if echoes[index] > 1e4 {
                let share = voices[index] / echoes[index]
                leak[index] = share < leak[index] ? leak[index] + 0.2 * (share - leak[index]) : min(leak[index] * 1.006, Self.mostLeak)
            }
            let remainder = Self.strength * leak[index] * echoes[index]
            gain[index] = remainder > 0 ? max(Self.floor, 1 - remainder / max(voices[index], voice[index], 1e-3)) : 1
            if gain[index] < 1 { changes = true }
        }
        if changes {
            var before = gain[0]
            for index in 0..<n {
                let now = gain[index], soft = (before + 2 * now + gain[min(index + 1, n - 1)]) / 4
                before = now
                time[index] *= soft
                time[n + index] *= index == 0 ? gain[n - 1] : soft
            }
        }
        Fourier.inverse(time, voice)
        vDSP_vmul(voice, 1, window, 1, voice, 1, vDSP_Length(Self.frame))
        vDSP_vadd(voice, 1, m + Place.tail, 1, m + Place.out, 1, length)
        (m + Place.tail).update(from: voice + n, count: n)
    }

    private static let strength: Float = 3
    private static let floor: Float = 0.1

    /// Starts again. Only numbers that are none any more can cause this.
    private mutating func forget(_ m: Floats) {
        let rest = heard, next = copy, out = ready
        self = EchoFilter()
        (heard, copy, ready) = (rest, next, out)
        memory.withUnsafeBufferPointer { m.update(from: $0.baseAddress!, count: Place.end) }
        memory = []
    }
}

/// Spectra of 256 samples.
private enum Fourier {
    private static let size = 256, order = vDSP_Length(8)
    /// Only ever read.
    nonisolated(unsafe) private static let setup = vDSP_create_fftsetup(order, FFTRadix(kFFTRadix2))!

    static func split(_ spectrum: UnsafeMutablePointer<Float>) -> DSPSplitComplex { DSPSplitComplex(realp: spectrum, imagp: spectrum + size / 2) }

    static func forward(_ time: UnsafeMutablePointer<Float>, _ spectrum: UnsafeMutablePointer<Float>) {
        var parts = split(spectrum), half: Float = 0.5
        time.withMemoryRebound(to: DSPComplex.self, capacity: size / 2) { vDSP_ctoz($0, 2, &parts, 1, vDSP_Length(size / 2)) }
        vDSP_fft_zrip(setup, &parts, 1, order, FFTDirection(FFT_FORWARD))
        vDSP_vsmul(spectrum, 1, &half, spectrum, 1, vDSP_Length(size))
    }

    /// The spectrum is gone afterwards.
    static func inverse(_ spectrum: UnsafeMutablePointer<Float>, _ time: UnsafeMutablePointer<Float>) {
        var parts = split(spectrum), scale = 1 / Float(size)
        vDSP_fft_zrip(setup, &parts, 1, order, FFTDirection(FFT_INVERSE))
        time.withMemoryRebound(to: DSPComplex.self, capacity: size / 2) { vDSP_ztoc(&parts, 1, $0, 2, vDSP_Length(size / 2)) }
        vDSP_vsmul(time, 1, &scale, time, 1, vDSP_Length(size))
    }
}
