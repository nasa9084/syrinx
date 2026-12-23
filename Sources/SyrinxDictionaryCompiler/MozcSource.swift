import Foundation
import Syrinx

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
            unknown: id("名詞,一般,*,*,*,*,*"), number: id("名詞,数,アラビア数字,*,*,*,*"), symbol: id("記号,一般,*,*,*,*,*")
        )
        builder.userForms = try userForms(features: features)
        builder.symbols = try symbols()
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

    // MARK: - Symbols

    /// symbol.tsv: "part of speech, symbol, readings separated by spaces, description, ...", in the order Mozc offers them
    private func symbols() throws -> [(reading: String, text: String, isRare: Bool)] {
        // Mozc's order goes by the first character: first as listed in ordering_rule.txt, then as in sorting_map.tsv
        var order: [String: Int] = [:]
        // A lone # is a symbol, not a comment
        for line in try lines("symbol/ordering_rule.txt") where !line.hasPrefix("#") || line == "#" {
            if order[line] == nil { order[line] = order.count }
        }
        for fields in try rules("rules/sorting_map.tsv") {
            guard fields.count >= 2, let code = UInt32(fields[1].dropFirst(2), radix: 16), let scalar = Unicode.Scalar(code)
            else { continue }
            if order[String(scalar)] == nil { order[String(scalar)] = order.count }
        }
        // Few look for these, and they have many of the readings that others also have
        let rare = ["変体仮名", "濁点付き仮名", "鼻濁音", "アイヌ語カナ", "ヒエログリフ"]

        var symbols: [(text: String, readings: [String], order: Int)] = []
        for line in try lines("symbol/symbol.tsv").dropFirst() where !line.hasPrefix("# ") {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard fields.count >= 3, let first = fields[1].unicodeScalars.first else { continue }
            let isRare = fields.count > 3 && rare.contains { fields[3].contains($0) }
            symbols.append(
                (fields[1], fields[2].split(separator: " ").map(String.init), isRare ? .max : order[String(first)] ?? .max - 1))
        }
        let sorted = symbols.enumerated().sorted { ($0.element.order, $0.offset) < ($1.element.order, $1.offset) }.map(\.element)
        return sorted.flatMap { symbol in
            symbol.readings.flatMap { reading in
                ([symbol.text] + [Self.inOtherWidth(symbol.text)].compactMap { $0 }).map { (reading, $0, symbol.order == .max) }
            }
        }
    }

    /// ！ for ! and ! for ！, or nil if the symbol does not come in two widths. Letters and digits do not count
    private static func inOtherWidth(_ text: String) -> String? {
        func isSign(_ unit: UInt16) -> Bool {
            (0x21...0x7E).contains(unit) && !(UnicodeScalar(UInt8(unit)).properties.isAlphabetic || (0x30...0x39).contains(unit))
        }
        let units = Array(text.utf16)
        if units.allSatisfy(isSign) { return String(decoding: units.map { $0 + 0xFEE0 }, as: UTF16.self) }
        if units.allSatisfy({ (0xFF01...0xFF5E).contains($0) && isSign($0 - 0xFEE0) }) {
            return String(decoding: units.map { $0 - 0xFEE0 }, as: UTF16.self)
        }
        return nil
    }

    // MARK: - Words of the user

    /// user_pos.def: "name, enum, inflection (* if none), feature with <cform>, cost", and
    /// cforms.def: "inflection, form, ending of the text, ending of the reading, pronunciation"
    private func userForms(features: [String]) throws -> [UserForm] {
        let kinds: [(name: String, kind: UserWordKind)] = [
            // Mozc's for words without a part of speech. Also takes する
            ("品詞なし", .noun),
            // A name can be either, and the words around it tell which
            ("姓", .personName), ("名", .personName), ("地名", .placeName),
            ("動詞ワ行五段", .godanVerb), ("動詞カ行五段", .godanVerb), ("動詞サ行五段", .godanVerb), ("動詞タ行五段", .godanVerb),
            ("動詞ナ行五段", .godanVerb), ("動詞マ行五段", .godanVerb), ("動詞ラ行五段", .godanVerb), ("動詞ガ行五段", .godanVerb),
            ("動詞バ行五段", .godanVerb), ("動詞一段", .ichidanVerb), ("形容詞", .adjective),
        ]
        let parts = try rules("rules/user_pos.def")
        let endings = try rules("rules/cforms.def")
        var forms: [UserForm] = []
        for (name, kind) in kinds {
            guard let part = parts.first(where: { $0[0] == name }), part.count >= 4 else {
                throw ReadError.malformed(file: "user_pos.def", line: name)
            }
            if part[2] == "*" {
                guard let id = features.firstIndex(where: { $0.hasPrefix(part[3]) }) else {
                    throw ReadError.malformed(file: "id.def", line: part[3])
                }
                forms.append(UserForm(kind: kind, ending: 0, pos: UInt16(id), suffix: []))
                continue
            }
            let inflections = endings.filter { $0.count >= 4 && $0[0] == part[2] }
            guard let ending = inflections.first(where: { $0[1] == "基本形" })?[3].utf16.first else {
                throw ReadError.malformed(file: "cforms.def", line: part[2])
            }
            for inflection in inflections {
                let feature = part[3].replacingOccurrences(of: "<cform>", with: inflection[1])
                // Not every form has an id of its own
                guard let id = features.firstIndex(of: feature) else { continue }
                forms.append(
                    UserForm(
                        kind: kind, ending: ending, pos: UInt16(id),
                        suffix: inflection[3] == "*" ? [] : Array(inflection[3].utf16)))
            }
        }
        return forms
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
