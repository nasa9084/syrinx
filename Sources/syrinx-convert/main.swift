import Foundation
import Syrinx

// Reads readings from standard input, one per line, and writes the candidates for each on a line, separated by tabs.
// A line can also have a tab and the text before the reading.
// With --phrases, writes the best conversion cut into phrases.
// With --prefix, each line is a reading, a tab and how the text must begin. Writes the best text, or nothing.
// With --user and a file of "reading, tab, text" lines (then a tab and the kind, unless it is a noun), also uses those words.
// With --learn, each line is a reading, a tab and the text to choose (then a tab and the text before). Learns it after writing the candidates.
// With --predict, also offers words that go on past the reading.
// With --correct, does that too and also corrects marks that were left out. --time can have it as well.
// With --keys, each line is the keys typed on a romaji keyboard instead, and one slip in them is corrected.
// With --today, also offers the dates of words like きょう.
// With --time, types each reading one character at a time instead and reports how long each character took.
guard CommandLine.arguments.count >= 2 else {
    FileHandle.standardError.write(Data("usage: syrinx-convert <dictionary> [--time | --phrases | --prefix | --learn | --predict | --correct | --keys | --today] [--user <file>]\n".utf8))
    exit(64)
}
let dictionary = try ConversionDictionary(contentsOf: URL(filePath: CommandLine.arguments[1]))
var options = Array(CommandLine.arguments.dropFirst(2))
var userWords: [UserWord] = []
if let index = options.firstIndex(of: "--user"), index + 1 < options.count {
    for line in try String(contentsOf: URL(filePath: options[index + 1]), encoding: .utf8).split(separator: "\n")
    where !line.hasPrefix("#") {
        let fields = line.split(separator: "\t").map(String.init)
        guard fields.count >= 2, let kind = fields.count > 2 ? UserWord.Kind(rawValue: fields[2]) : .noun else {
            FileHandle.standardError.write(Data("not a word: \(line)\n".utf8))
            exit(65)
        }
        userWords.append(UserWord(reading: fields[0], text: fields[1], kind: kind))
    }
    options.removeSubrange(index...(index + 1))
}
let mode = options.first
let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute], from: Date())
let now = CalendarTime(year: parts.year!, month: parts.month!, day: parts.day!, hour: parts.hour!, minute: parts.minute!)

if mode == "--time" {
    var times: [Double] = []
    while let line = readLine() {
        let converter = Converter(dictionary: dictionary)
        converter.userWords = userWords
        for length in 1...max(line.count, 1) {
            let reading = String(line.prefix(length))
            let start = ContinuousClock.now
            _ = converter.candidates(for: reading, predicts: true, corrects: options.contains("--correct"))
            times.append((ContinuousClock.now - start) / .milliseconds(1))
        }
    }
    times.sort()
    func at(_ ratio: Double) -> String { String(format: "%.2f", times[Int(Double(times.count - 1) * ratio)]) }
    print("keys \(times.count)  median \(at(0.5)) ms  p95 \(at(0.95)) ms  p99 \(at(0.99)) ms  max \(at(1)) ms")
} else {
    let converter = Converter(dictionary: dictionary)
    converter.userWords = userWords
    while let line = readLine() {
        if mode == "--phrases" {
            print(converter.phrases(for: line).map(\.text).joined(separator: "|"))
        } else if mode == "--slips" {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            print(converter.slips(fields[0], after: fields.count > 1 ? fields[1] : "").map { "\($0.reading)\t\($0.kind)\t\($0.cost)" }.joined(separator: "\t"))
        } else if mode == "--costs" {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            print(converter.scored(fields[0], after: fields.count > 1 ? fields[1] : "", limit: 60).map { "\($0.text)\t\($0.cost)" }.joined(separator: "\t"))
        } else if mode == "--keys" {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            print(converter.candidates(forKeys: fields[0], after: fields.count > 1 ? fields[1] : "").map(\.text).joined(separator: "\t"))
        } else if mode == "--prefix" {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            print(converter.bestText(for: fields[0], beginningWith: fields.count > 1 ? fields[1] : "") ?? "")
            fflush(nil)
        } else if mode == "--learn" {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            let context = fields.count > 2 ? fields[2] : ""
            let whole = converter.candidates(for: fields[0], after: context).filter { $0.readingLength == fields[0].utf16.count }
            print(whole.map(\.text).joined(separator: "\t"))
            if fields.count > 1, !fields[1].isEmpty { converter.learn(fields[1], for: fields[0], after: context) }
        } else {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            let whole = converter.candidates(for: fields.first ?? "", after: fields.count > 1 ? fields[1] : "", predicts: mode == "--predict" || mode == "--correct", corrects: mode == "--correct", now: mode == "--today" ? now : nil)
                .filter { $0.readingLength == fields[0].utf16.count }
            print(whole.map(\.text).joined(separator: "\t"))
        }
    }
}
