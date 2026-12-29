// Trains the guess in Sources/Volaire/Hunch.swift. See README.md in this folder.
//
//   swiftc -Ounchecked -o hunch Sources/Volaire/Hunch.swift Scripts/hunch/main.swift
//   hunch embed SCENES.jsonl OUT.bin [part parts] [grow]   numbers for every scene; with `grow` also for its first few words
//   hunch train OUT.net IN.bin ...                         a network from them
//   hunch check NET SCENES.jsonl [words]                   how it does, also when it hears only the first words
import Accelerate
import Foundation

struct Row: Decodable {
    let words: String, state: Utterance.State, request: String, shown: String, ago: Double, sound: Utterance.Sound, before: [Said], aimed: Bool
    let clear: Bool?
    struct Said: Decodable {
        let line: Utterance.Line
        init(from decoder: any Decoder) throws {
            var both = try decoder.unkeyedContainer()
            line = Utterance.Line(text: try both.decode(String.self), isAimed: try both.decode(Bool.self))
        }
    }
    func utterance(_ count: Int? = nil) -> Utterance {
        Utterance(words: count.map { words.split(separator: " ").prefix($0).joined(separator: " ") } ?? words, state: state, request: request, shown: shown, ago: ago, sound: sound, before: before.map(\.line))
    }
}

func read(_ path: String) -> [Row] {
    try! String(contentsOfFile: path, encoding: .utf8).split(separator: "\n").map { try! JSONDecoder().decode(Row.self, from: Data($0.utf8)) }
}

struct Random { // Fast, and the same every time.
    var state: UInt64
    mutating func next() -> Float { state ^= state << 13; state ^= state >> 7; state ^= state << 17; return Float(state >> 40) / Float(1 << 24) }
    mutating func bell() -> Float { sqrt(-2 * log(max(next(), 1e-7))) * cos(2 * .pi * next()) }
}

let size = Hunch.inputs, hidden = 48, rounds = 6, nets = 3, batch = 128, decay: Float = 0.02, drop: Float = 0.4

func embed(_ args: [String]) {
    let hunch = Hunch(net: nil)!, grows = args.contains("grow"), parts = args.count > 3 ? Int(args[3])! : 1, part = args.count > 3 ? Int(args[2])! : 0
    var random = Random(state: UInt64(part + 1) &* 0x9E37_79B9_7F4A_7C15), out: [Float] = []
    for (index, row) in read(args[0]).enumerated() where index % parts == part {
        let count = row.words.split(separator: " ").count
        out += [row.aimed ? 1 : 0] + hunch.numbers(for: row.utterance())
        if grows, count > 4 { out += [row.aimed ? 1 : 0] + hunch.numbers(for: row.utterance(3 + Int(random.next() * Float(count - 3)))) }
    }
    try! out.withUnsafeBytes { Data($0) }.write(to: URL(filePath: args[1]))
    print(args[1], out.count / (size + 1), "rows")
}

func train(_ args: [String]) {
    var x: [Float] = [], y: [Float] = []
    for path in args.dropFirst() {
        try! Data(contentsOf: URL(filePath: path)).withUnsafeBytes { raw in
            let all = raw.bindMemory(to: Float.self)
            for start in stride(from: 0, to: all.count, by: size + 1) { y.append(all[start]); x += all[(start + 1)..<(start + 1 + size)] }
        }
    }
    let rows = y.count
    var mean = [Float](repeating: 0, count: size), spread = mean
    for column in 0..<size {
        x.withUnsafeBufferPointer { vDSP_normalize($0.baseAddress! + column, size, nil, 1, &mean[column], &spread[column], vDSP_Length(rows)) }
        spread[column] = max(spread[column], 1e-3)
        for row in 0..<rows { x[row * size + column] = max(-6, min(6, (x[row * size + column] - mean[column]) / spread[column])) }
    }
    var file = Data()
    func put(_ numbers: some Sequence<Float>) { for number in numbers { withUnsafeBytes(of: Float16(number).bitPattern.littleEndian) { file.append(contentsOf: $0) } } }
    for whole in [Hunch.Net.magic, Int32(size), Int32(hidden)] { withUnsafeBytes(of: whole.littleEndian) { file.append(contentsOf: $0) } }
    put(mean); put(spread)
    for seed in 1...nets { put(learn(x, y, seed: UInt64(seed))) }
    try! file.write(to: URL(filePath: args[0]))
    print(args[0], rows, "rows,", file.count, "bytes")
}

/// Adam, with dropout. The weights in one row: into the hidden layer, its bias, out of it, and the last bias.
func learn(_ x: [Float], _ y: [Float], seed: UInt64) -> [Float] {
    let total = size * hidden + 2 * hidden + 1, bias = size * hidden, out = bias + hidden
    var random = Random(state: seed &* 0x9E37_79B9_7F4A_7C15)
    var w = [Float](repeating: 0, count: total), slope = w, pace = w, force = w, step: Float = 0, order = Array(y.indices)
    for index in 0..<bias { w[index] = random.bell() / sqrt(Float(size)) }
    for index in out..<(total - 1) { w[index] = random.bell() / sqrt(Float(hidden)) }
    for round in 0..<rounds {
        for index in order.indices.reversed() { order.swapAt(index, Int(random.next() * Float(index + 1))) }
        let rate = 0.0012 * (1 - Float(round) / Float(rounds)) + 0.00003
        for start in stride(from: 0, to: order.count - batch + 1, by: batch) {
            let mine = order[start..<(start + batch)]
            var input: [Float] = []
            input.reserveCapacity(batch * size)
            for row in mine { input += x[(row * size)..<((row + 1) * size)] }
            for index in input.indices where random.next() < drop / 2 { input[index] = 0 }
            var layer = [Float](repeating: 0, count: batch * hidden), back = layer
            cblas_sgemm(CblasRowMajor, CblasNoTrans, CblasNoTrans, Int32(batch), Int32(hidden), Int32(size), 1, input, Int32(size), w, Int32(hidden), 0, &layer, Int32(hidden))
            for (line, row) in mine.enumerated() {
                var sum = w[total - 1], keep = [Float](repeating: 0, count: hidden)
                for unit in 0..<hidden {
                    keep[unit] = random.next() < drop ? 0 : 1 / (1 - drop)
                    layer[line * hidden + unit] = max(0, layer[line * hidden + unit] + w[bias + unit]) * keep[unit]
                    sum += layer[line * hidden + unit] * w[out + unit]
                }
                let error = (1 / (1 + exp(-sum)) - (y[row] * 0.94 + 0.03)) / Float(batch)
                for unit in 0..<hidden {
                    if layer[line * hidden + unit] > 0 { back[line * hidden + unit] = error * w[out + unit] * keep[unit] }
                    force[bias + unit] = (line == 0 ? 0 : force[bias + unit]) + back[line * hidden + unit]
                    force[out + unit] = (line == 0 ? 0 : force[out + unit]) + error * layer[line * hidden + unit]
                }
                force[total - 1] = (line == 0 ? 0 : force[total - 1]) + error
            }
            cblas_sgemm(CblasRowMajor, CblasTrans, CblasNoTrans, Int32(size), Int32(hidden), Int32(batch), 1, input, Int32(size), back, Int32(hidden), 0, &force, Int32(hidden))
            step += 1
            let scale = rate * sqrt(1 - pow(0.999, step)) / (1 - pow(0.9, step))
            for index in 0..<total {
                slope[index] = 0.9 * slope[index] + 0.1 * force[index]
                pace[index] = 0.999 * pace[index] + 0.001 * force[index] * force[index]
                w[index] -= scale * slope[index] / (sqrt(pace[index]) + 1e-8) + rate * decay * w[index]
            }
        }
    }
    return w
}

func check(_ args: [String]) {
    let hunch = Hunch(net: Hunch.Net(try! Data(contentsOf: URL(filePath: args[0])))!)!, count = args.count > 2 ? Int(args[2])! : nil
    let rows = read(args[1]).filter { $0.clear != false && $0.words.split(separator: " ").count > count ?? 0 }, start = Date()
    let all = rows.map { ($0.aimed, hunch.likelihood($0.utterance(count))!) }, time = Date().timeIntervalSince(start) / Double(rows.count)
    let mine = all.filter(\.0).map(\.1), others = all.filter { !$0.0 }.map(\.1)
    let right = mine.reduce(0.0) { sum, one in sum + others.reduce(0.0) { $0 + ($1 < one ? 1 : $1 == one ? 0.5 : 0) } } / Double(max(1, mine.count * others.count))
    print(String(format: "%d for Volaire, %d not. In order: %.3f. %.0f ms each", mine.count, others.count, right, time * 1000))
    for line in [0.1, 0.3, 0.4, 0.5, 0.6, 0.7] { print(String(format: "  from %.1f on: %3d for Volaire, %3d not", line, mine.count { $0 >= line }, others.count { $0 >= line })) }
}

let args = Array(CommandLine.arguments.dropFirst())
switch args.first {
case "embed": embed(Array(args.dropFirst()))
case "train": train(Array(args.dropFirst()))
case "check": check(Array(args.dropFirst()))
default: print("hunch embed | train | check. See the top of this file.")
}
