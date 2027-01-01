import Foundation
import Syrinx
import SyrinxDictionaryCompiler

// Learns which words go together from sentences: syrinx-train <dictionary> <output> <file>...
// Each line of the files is the text before, a reading and how it is written, separated by tabs. A file name can have *3 at its
// end to count each line three times.
//
// For each line, the converter's cheapest candidates are what could be written, and the line says which is right. The weights of
// the features (WordPairs) are fitted to make the right one the likeliest (logistic regression over the candidates, on top of
// the dictionary's own costs). L1 regularization leaves most of them at 0.
func setting(_ name: String, _ value: Double) -> Double { ProcessInfo.processInfo.environment[name].flatMap(Double.init) ?? value }
let candidateLimit = Int(setting("CANDIDATES", 20))
/// A difference of this much in cost makes a candidate e times likelier
let costScale = Float(setting("SCALE", 500))
/// Candidates this much dearer than the best and the right one hardly change anything
let farCost: Int32 = 5_000
let regularization = Float(setting("L1", 0.01))
let learningRate = Float(setting("RATE", 0.1))
let rounds = Int(setting("ROUNDS", 3))
/// Features rarer than this say little
let minimumCount = UInt8(setting("COUNT", 4))

guard CommandLine.arguments.count >= 4 else {
    FileHandle.standardError.write(Data("usage: syrinx-train <dictionary> <output> <file>...\n".utf8))
    exit(64)
}
let dictionary = try ConversionDictionary(contentsOf: URL(filePath: CommandLine.arguments[1]))
let threads = ProcessInfo.processInfo.activeProcessorCount
let start = ContinuousClock.now
func log(_ text: String) { FileHandle.standardError.write(Data("\((ContinuousClock.now - start).components.seconds)s \(text)\n".utf8)) }

/// Lines with their candidates. Candidate i is text[texts[i]..<texts[i + 1]], and line j has the candidates lines[j]..<lines[j + 1].
/// The text before comes first among the texts of a line
struct Examples {
    var text: [UInt16] = []
    var texts: [Int] = [0]
    var scores: [Float] = []
    var lines: [Int] = [0]
    /// Which candidate of the line is right, and how many times it counts
    var answers: [UInt8] = []
    var times: [Float] = []

    mutating func append(_ new: [UInt16], score: Float) {
        text += new
        texts.append(text.count)
        scores.append(score)
    }

    mutating func add(_ line: Substring, times count: Float) {
        let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        guard fields.count >= 3 else { return }
        var candidates = dictionary.unrankedTexts(for: fields[1], after: fields[0], limit: candidateLimit)
        let right = WordPairs.withoutNumbers(Array(fields[2].utf16))
        guard candidates.count > 1, let index = candidates.firstIndex(where: { WordPairs.withoutNumbers($0.text) == right }) else { return }
        // The same but for how a number is written
        let answer = candidates[index]
        candidates.removeAll { $0.text != answer.text && WordPairs.withoutNumbers($0.text) == right }
        let farthest = max(answer.cost, candidates[0].cost) + farCost
        candidates.removeAll { $0.text != answer.text && $0.cost > farthest }
        guard candidates.count > 1 else { return }
        append(WordPairs.withoutNumbers(Array(fields[0].utf16.suffix(WordPairs.contextLength))), score: 0)
        for candidate in candidates { append(candidate.text, score: Float(candidates[0].cost - candidate.cost) / costScale) }
        lines.append(scores.count)
        answers.append(UInt8(candidates.firstIndex { $0.text == answer.text }!))
        times.append(count)
    }

    /// The features of each candidate that not all of them have
    func features(ofLine line: Int, _ found: inout [[UInt32]]) {
        let first = lines[line]
        let count = lines[line + 1] - first - 1
        let context = Array(text[texts[first]..<texts[first + 1]])
        while found.count < count { found.append([]) }
        for index in 0..<count {
            found[index].removeAll(keepingCapacity: true)
            WordPairs.forEachFeature(of: Array(text[texts[first + 1 + index]..<texts[first + 2 + index]]), after: context) { found[index].append($0) }
        }
        var common = Set(found[0])
        for index in 1..<count where !common.isEmpty { common.formIntersection(found[index]) }
        if !common.isEmpty { for index in 0..<count { found[index].removeAll(where: common.contains) } }
    }
}

final class Box<Value>: @unchecked Sendable {
    var value: Value
    init(_ value: Value) { self.value = value }
}

nonisolated(unsafe) let parts = UnsafeMutablePointer<Examples>.allocate(capacity: threads)
parts.initialize(repeating: Examples(), count: threads)
var lineCount = 0
for argument in CommandLine.arguments[3...] {
    let pieces = argument.split(separator: "*")
    let times = pieces.count > 1 ? Float(pieces[1])! : 1
    let input = try String(contentsOf: URL(filePath: String(pieces[0])), encoding: .utf8).split(separator: "\n")
    lineCount += input.count
    DispatchQueue.concurrentPerform(iterations: threads) { thread in
        for index in stride(from: thread, to: input.count, by: threads) { parts[thread].add(input[index], times: times) }
    }
    log("\(pieces[0]): \(input.count) lines, \((0..<threads).reduce(0) { $0 + parts[$1].answers.count }) examples so far")
}
let count = (0..<threads).reduce(0) { $0 + parts[$1].answers.count }

// Number the features that are common enough, counting those of the right candidates and of the likeliest others
nonisolated(unsafe) let counts = UnsafeMutablePointer<UInt8>.allocate(capacity: 1 << 32)
counts.initialize(repeating: 0, count: 1 << 32)
DispatchQueue.concurrentPerform(iterations: threads) { thread in
    var found: [[UInt32]] = []
    for line in parts[thread].answers.indices {
        parts[thread].features(ofLine: line, &found)
        let answer = Int(parts[thread].answers[line])
        for candidate in answer == 0 ? [0, 1] : [0, answer] {
            for feature in found[candidate] where counts[Int(feature)] < 250 { counts[Int(feature)] += 1 }
        }
    }
}
/// For each 64 keys, which are numbered, and the number of the first
nonisolated(unsafe) let used = UnsafeMutablePointer<UInt64>.allocate(capacity: 1 << 26)
nonisolated(unsafe) let firsts = UnsafeMutablePointer<UInt32>.allocate(capacity: 1 << 26)
var keyCount = 0
for block in 0..<(1 << 26) {
    var bits: UInt64 = 0
    for bit in 0..<64 where counts[block << 6 + bit] >= minimumCount { bits |= 1 << UInt64(bit) }
    (used + block).initialize(to: bits)
    (firsts + block).initialize(to: UInt32(keyCount))
    keyCount += bits.nonzeroBitCount
}
counts.deallocate()
@Sendable func number(of key: UInt32) -> Int? {
    let bit = UInt64(1) << UInt64(key & 63)
    let bits = used[Int(key >> 6)]
    return bits & bit == 0 ? nil : Int(firsts[Int(key >> 6)]) + (bits & (bit - 1)).nonzeroBitCount
}
log("\(keyCount) features")

// The threads change the same weights without waiting for each other. They seldom touch the same one
nonisolated(unsafe) let weights = UnsafeMutablePointer<Float>.allocate(capacity: keyCount)
nonisolated(unsafe) let squares = UnsafeMutablePointer<Float>.allocate(capacity: keyCount)
weights.initialize(repeating: 0, count: keyCount)
squares.initialize(repeating: 0.01, count: keyCount)
let lock = NSLock()
for round in 1...rounds {
    let right = Box(0)
    DispatchQueue.concurrentPerform(iterations: threads) { thread in
        var found = 0
        var features: [[UInt32]] = []
        var numbers: [[Int]] = []
        var scores: [Float] = []
        // Neighbouring lines are alike: go through them in another order
        let size = parts[thread].answers.count
        var step = 1_000_003
        while size % step == 0 { step += 2 }
        for index in 0..<size {
            let line = index * step % size
            parts[thread].features(ofLine: line, &features)
            let first = parts[thread].lines[line] + 1
            let count = parts[thread].lines[line + 1] - first
            let answer = Int(parts[thread].answers[line])
            let times = parts[thread].times[line]
            scores.removeAll(keepingCapacity: true)
            numbers.removeAll(keepingCapacity: true)
            for candidate in 0..<count {
                let own = features[candidate].compactMap { number(of: $0) }
                scores.append(own.reduce(parts[thread].scores[first + candidate]) { $0 + weights[$1] })
                numbers.append(own)
            }
            let highest = scores.max()!
            if scores[answer] == highest { found += 1 }
            var sum: Float = 0
            for index in scores.indices {
                scores[index] = exp(scores[index] - highest)
                sum += scores[index]
            }
            for candidate in 0..<count {
                let gradient = (scores[candidate] / sum - (candidate == answer ? 1 : 0)) * times
                guard abs(gradient) > 1e-3 else { continue }
                for feature in numbers[candidate] {
                    squares[feature] += gradient * gradient
                    let rate = learningRate / squares[feature].squareRoot()
                    let weight = weights[feature] - rate * gradient
                    weights[feature] = weight > 0 ? max(0, weight - rate * regularization) : min(0, weight + rate * regularization)
                }
            }
        }
        lock.withLock { right.value += found }
    }
    log("round \(round): \(right.value * 10000 / count) of 10000 right")
}

var pairs: [(key: UInt32, weight: Int8)] = []
for block in 0..<(1 << 26) where used[block] != 0 {
    for bit in 0..<UInt32(64) where used[block] & (1 << UInt64(bit)) != 0 {
        let key = UInt32(block) << 6 | bit
        let weight = (weights[number(of: key)!] * costScale / Float(WordPairs.unit)).rounded()
        if weight != 0 { pairs.append((key, Int8(max(-127, min(127, weight))))) }
    }
}
try WordPairFile.write(pairs).write(to: URL(filePath: CommandLine.arguments[2]))
log("\(pairs.count) weights")
