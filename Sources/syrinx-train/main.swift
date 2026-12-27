import Foundation
import Syrinx
import SyrinxDictionaryCompiler

// Learns which words go together from sentences: syrinx-train <dictionary> <output> [--from <weights>] <file>... [--homophones <file>...]
// Each line of the files is the text before, a reading and how it is written, separated by tabs.
//
// For each line, the converter's best candidates are what could be written, and the line says which is right. The weights of the
// features (WordPairs) are fitted to make the right one the likeliest (logistic regression over the candidates, on top of the
// dictionary's own costs). L1 regularization leaves most of them at 0.
//
// The files after --homophones only teach which word is meant, not how people like to write it or how common it is: there are
// many more sentences of films and of Wikipedia than of what people type.
//
// --from <weights> starts with the weights of an earlier run, and only changes them where the files ask for it: for a few examples
// more. Training on everything again also changes, by chance, how many other words are written.
let candidateLimit = 20
/// A difference of this much in cost makes a candidate e times likelier
let costScale: Float = 500
let regularization: Float = 0.01
let learningRate: Float = 0.1
let rounds = 4
/// Features rarer than this say little
let minimumCount = 5

guard CommandLine.arguments.count >= 4 else {
    FileHandle.standardError.write(Data("usage: syrinx-train <dictionary> <output> [--from <weights>] <file>... [--homophones <file>...]\n".utf8))
    exit(64)
}
let dictionary = try ConversionDictionary(contentsOf: URL(filePath: CommandLine.arguments[1]))
let threads = ProcessInfo.processInfo.activeProcessorCount
func log(_ text: String) { FileHandle.standardError.write(Data((text + "\n").utf8)) }

/// The kanji and katakana of a text
func wordCharacters(_ text: [UInt16]) -> Set<UInt16> {
    Set(text.filter { (0x4E00...0x9FFF).contains($0) || (0x30A1...0x30FA).contains($0) })
}

/// Lines with their candidates. Candidate i has the features features[starts[i]..<starts[i + 1]], and line j the candidates
/// lines[j]..<lines[j + 1]
struct Examples {
    var features: [UInt32] = []
    var starts: [Int] = [0]
    var scores: [Float] = []
    var lines: [Int] = [0]
    /// Which candidate of the line is right
    var answers: [Int] = []
    var read = 0

    mutating func add(_ line: Substring, homophones: Bool) {
        let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        guard fields.count >= 3 else { return }
        read += 1
        var candidates = dictionary.unrankedTexts(for: fields[1], after: fields[0], limit: candidateLimit)
        let text = Array(fields[2].utf16)
        if homophones {
            // One that only has more or less of it in kana is the same words
            let characters = wordCharacters(text)
            candidates.removeAll {
                guard $0.text != text else { return false }
                let others = wordCharacters($0.text)
                return others.isSubset(of: characters) || characters.isSubset(of: others)
            }
        }
        guard candidates.count > 1, let answer = candidates.firstIndex(where: { $0.text == text }) else { return }
        let context = Array(fields[0].utf16)
        let all = candidates.map { candidate in
            var keys: [UInt32] = []
            WordPairs.forEachFeature(of: candidate.text, after: context, onlyPairs: homophones) { keys.append($0) }
            return keys
        }
        // What every candidate has tells nothing
        var common = Set(all[0])
        for keys in all { common.formIntersection(keys) }
        for (keys, candidate) in zip(all, candidates) {
            features += keys.filter { !common.contains($0) }
            starts.append(features.count)
            scores.append(Float(candidates[0].cost - candidate.cost) / costScale)
        }
        lines.append(scores.count)
        answers.append(answer)
    }
}

final class Box<Value>: @unchecked Sendable {
    var value: Value
    init(_ value: Value) { self.value = value }
}

var paths = Array(CommandLine.arguments[3...])
var earlier: [UInt32: Int8] = [:]
if let index = paths.firstIndex(of: "--from"), index + 1 < paths.count {
    let pairs = try WordPairFile.read(Data(contentsOf: URL(filePath: paths[index + 1])))
    earlier = Dictionary(uniqueKeysWithValues: pairs.map { ($0.key, $0.weight) })
    paths.removeSubrange(index...(index + 1))
}
var inputs: [Substring] = []
var plainCount: Int?
for path in paths {
    if path == "--homophones" {
        plainCount = inputs.count
        continue
    }
    inputs += try String(contentsOf: URL(filePath: path), encoding: .utf8).split(separator: "\n")
}
// Every thread gets some of each file, in the same order each time
let input = inputs
let homophones = (plainCount ?? inputs.count)..<inputs.count
let parts = Box([Examples](repeating: Examples(), count: threads))
let lock = NSLock()
DispatchQueue.concurrentPerform(iterations: threads) { thread in
    var examples = Examples()
    for index in stride(from: thread, to: input.count, by: threads) {
        examples.add(input[index], homophones: homophones.contains(index))
    }
    lock.withLock { parts.value[thread] = examples }
}
let count = parts.value.reduce(0) { $0 + $1.answers.count }
log("\(input.count) lines, \(count) with the answer among the candidates")

// Number the features that are common enough
var counts: [UInt32: Int] = [:]
for part in parts.value {
    for (line, answer) in part.answers.enumerated() {
        for candidate in Set([part.lines[line], part.lines[line] + answer]) {
            for feature in part.features[part.starts[candidate]..<part.starts[candidate + 1]] { counts[feature, default: 0] += 1 }
        }
    }
}
let keys = Set(counts.filter { $0.value >= minimumCount }.keys).union(earlier.keys).sorted()
let numbers = Dictionary(uniqueKeysWithValues: keys.enumerated().map { ($0.element, UInt32($0.offset)) })
for thread in 0..<threads {
    var part = parts.value[thread]
    parts.value[thread] = Examples()
    for index in part.features.indices { part.features[index] = numbers[part.features[index]] ?? .max }
    parts.value[thread] = part
}
log("\(keys.count) features")

// The threads change the same weights without waiting for each other. They seldom touch the same one
nonisolated(unsafe) let weights = UnsafeMutablePointer<Float>.allocate(capacity: keys.count)
/// Regularization pulls the weights towards these
nonisolated(unsafe) let origins = UnsafeMutablePointer<Float>.allocate(capacity: keys.count)
nonisolated(unsafe) let squares = UnsafeMutablePointer<Float>.allocate(capacity: keys.count)
for (index, key) in keys.enumerated() {
    (origins + index).initialize(to: Float(earlier[key] ?? 0) * Float(WordPairs.unit) / costScale)
    (weights + index).initialize(to: origins[index])
}
squares.initialize(repeating: 0.01, count: keys.count)
for round in 1...rounds {
    let right = Box(0)
    DispatchQueue.concurrentPerform(iterations: threads) { thread in
        let part = parts.value[thread]
        var found = 0
        var scores: [Float] = []
        // Neighbouring lines are alike: go through them in another order
        let size = part.answers.count
        var step = 7919
        while size % step == 0 { step += 2 }
        for index in 0..<size {
            let line = index * step % size
            let candidates = part.lines[line]..<part.lines[line + 1]
            scores.removeAll(keepingCapacity: true)
            for candidate in candidates {
                var score = part.scores[candidate]
                for feature in part.features[part.starts[candidate]..<part.starts[candidate + 1]] where feature != .max {
                    score += weights[Int(feature)]
                }
                scores.append(score)
            }
            let highest = scores.max()!
            if scores[part.answers[line]] == highest { found += 1 }
            var sum: Float = 0
            for index in scores.indices {
                scores[index] = exp(scores[index] - highest)
                sum += scores[index]
            }
            for (index, candidate) in candidates.enumerated() {
                let gradient = scores[index] / sum - (index == part.answers[line] ? 1 : 0)
                guard abs(gradient) > 1e-4 else { continue }
                for feature in part.features[part.starts[candidate]..<part.starts[candidate + 1]] where feature != .max {
                    let feature = Int(feature)
                    squares[feature] += gradient * gradient
                    let rate = learningRate / squares[feature].squareRoot()
                    let weight = weights[feature] - rate * gradient
                    let origin = origins[feature]
                    weights[feature] =
                        weight > origin ? max(origin, weight - rate * regularization) : min(origin, weight + rate * regularization)
                }
            }
        }
        lock.withLock { right.value += found }
    }
    log("round \(round): \(right.value * 1000 / count) of 1000 right")
}

let pairs: [(key: UInt32, weight: Int8)] = keys.enumerated().compactMap { index, key in
    let weight = (weights[index] * costScale / Float(WordPairs.unit)).rounded()
    return weight == 0 ? nil : (key, Int8(max(-127, min(127, weight))))
}
try WordPairFile.write(pairs).write(to: URL(filePath: CommandLine.arguments[2]))
log("\(pairs.count) weights")
