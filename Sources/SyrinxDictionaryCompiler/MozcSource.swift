import Foundation

/// Reads the dictionary and grammar published with Mozc (src/data).
public struct MozcSource {
    public enum ReadError: Error {
        case malformed(file: String, line: String)
    }

    private let directory: URL

    /// - Parameter directory: Mozc's src/data
    public init(directory: URL) {
        self.directory = directory
    }

    public func builder() throws -> DictionaryBuilder {
        // "id feature,feature,..."
        let features = try lines("dictionary_oss/id.def").map { line in
            String(line.split(separator: " ", maxSplits: 1).last ?? "")
        }
        let costs = try lines("dictionary_oss/connection_single_column.txt").dropFirst().map { line in
            guard let cost = Int16(line) else { throw ReadError.malformed(file: "connection_single_column.txt", line: line) }
            return cost
        }
        var builder = DictionaryBuilder(posCount: features.count, connection: Array(costs))
        builder.words = try words()
        func id(_ feature: String) throws -> UInt16 {
            guard let id = features.firstIndex(of: feature) else { throw ReadError.malformed(file: "id.def", line: feature) }
            return UInt16(id)
        }
        builder.fallbackPOS = try (
            unknown: id("名詞,一般,*,*,*,*,*"), number: id("名詞,数,アラビア数字,*,*,*,*"), symbol: id("記号,一般,*,*,*,*,*"),
            // Mozc's part of speech for words the user registers without one. Also takes する
            userNoun: id("名詞,サ変接続,*,*,*,*,*")
        )
        (builder.startPenalties, builder.endPenalties) = try penalties(features: features)
        builder.isPhraseBoundary = try boundaryRules(features: features)
        return builder
    }

    private func lines(_ path: String) throws -> [String] {
        try String(contentsOf: directory.appending(path: path), encoding: .utf8)
            .split(separator: "\n").map(String.init)
    }

    private func rules(_ path: String) throws -> [[String]] {
        try lines(path).filter { !$0.hasPrefix("#") }
            .map { $0.split(whereSeparator: \.isWhitespace).map(String.init) }
            .filter { !$0.isEmpty }
    }

    // MARK: - Words

    private func words() throws -> [DictionaryBuilder.Word] {
        var words: [DictionaryBuilder.Word] = []
        for index in 0..<10 {
            let file = "dictionary_oss/dictionary0\(index).txt"
            for line in try lines(file) {
                let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
                guard fields.count >= 5, let left = UInt16(fields[1]), let right = UInt16(fields[2]),
                    let cost = Int(fields[3])
                else { throw ReadError.malformed(file: file, line: line) }
                words.append(
                    .init(reading: String(fields[0]), surface: String(fields[4]), left: left, right: right, cost: cost))
            }
        }

        // Words Mozc leaves out
        let filters = try lines("dictionary_oss/dictionary_filter.tsv").filter { !$0.hasPrefix("#") }.map { line in
            let fields = line.split(separator: "\t").map(String.init)
            return try (NSRegularExpression(pattern: "^(?:\(fields[0]))$"), NSRegularExpression(pattern: "^(?:\(fields[1]))$"))
        }
        words.removeAll { word in
            // Regular expressions are slow: try them only on readings that can match
            guard let first = word.reading.first, "みのおは".contains(first) else { return false }
            return filters.contains { $0.0.matches(word.reading) && $0.1.matches(word.surface) }
        }

        // Words Mozc adds with the part of speech and about the cost of another
        var indexes: [String: [Int]] = [:]
        for (index, word) in words.enumerated() { indexes[word.reading + "\t" + word.surface, default: []].append(index) }
        for line in try lines("dictionary_oss/aux_dictionary.tsv") where !line.hasPrefix("#") {
            let fields = line.split(separator: "\t").map(String.init)
            guard fields.count == 5, let offset = Int(fields[4]) else {
                throw ReadError.malformed(file: "aux_dictionary.tsv", line: line)
            }
            for index in indexes[fields[2] + "\t" + fields[3]] ?? [] {
                var word = words[index]
                word.reading = fields[0]
                word.surface = fields[1]
                word.cost += offset
                words.append(word)
            }
        }
        return words
    }

    // MARK: - Grammar

    /// boundary.def: "PREFIX|SUFFIX pattern cost". The first rule that matches applies
    private func penalties(features: [String]) throws -> (start: [UInt16], end: [UInt16]) {
        let rules = try rules("rules/boundary.def").map { fields in
            guard fields.count == 3, let cost = UInt16(fields[2]) else {
                throw ReadError.malformed(file: "boundary.def", line: fields.joined(separator: " "))
            }
            return (label: fields[0], pattern: try Self.boundaryPattern(fields[1]), cost: cost)
        }
        func penalties(_ label: String) -> [UInt16] {
            features.map { feature in rules.first { $0.label == label && $0.pattern.matches(feature) }?.cost ?? 0 }
        }
        return (penalties("PREFIX"), penalties("SUFFIX"))
    }

    /// A pattern ends at the end of a field unless it ends with a comma
    private static func boundaryPattern(_ pattern: String) throws -> NSRegularExpression {
        let expression = "^" + pattern.replacingOccurrences(of: "*", with: "[^,]+")
        return try NSRegularExpression(pattern: pattern.hasSuffix(",") ? expression : expression + "(?:,|$)")
    }

    /// segmenter.def: "left-word-pattern right-word-pattern true|false". The first rule that matches applies
    private func boundaryRules(features: [String]) throws -> (Int, Int) -> Bool {
        struct Rule {
            var before: [Bool]
            var after: [Bool]
            var isBoundary: Bool
        }
        func matches(_ pattern: String) throws -> [Bool] {
            if pattern == "*" { return features.map { _ in true } }
            let expression = try NSRegularExpression(pattern: "^(?:" + pattern.replacingOccurrences(of: "*", with: "[^,]+") + ")")
            return features.map(expression.matches)
        }
        let rules = try rules("rules/segmenter.def").map { fields in
            guard fields.count == 3 else {
                throw ReadError.malformed(file: "segmenter.def", line: fields.joined(separator: " "))
            }
            return Rule(before: try matches(fields[0]), after: try matches(fields[1]), isBoundary: fields[2] == "true")
        }
        return { right, left in
            // Nothing to separate from the start or the end of the text
            if right == 0 || left == 0 { return true }
            return rules.first { $0.before[right] && $0.after[left] }?.isBoundary ?? true
        }
    }
}

extension NSRegularExpression {
    fileprivate func matches(_ text: String) -> Bool {
        firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }
}
