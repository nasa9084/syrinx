/// Which words go together, learned from sentences (Training/README.md): 雪 with 降る, not with 振る.
///
/// Works on the text alone. It is cut into runs: a run of kanji or of katakana and the hiragana after it, which hold the
/// particle or the ending. A feature is a run with what is around it, and has a weight if it told right from wrong
/// conversions in training.
package struct WordPairs {
    /// The keys of the features, ascending, and their weights in units of `unit`
    let keys: UnsafeBufferPointer<UInt32>
    let weights: UnsafeBufferPointer<Int8>
    /// Where the keys with each value of their upper bits start (one more at the end)
    let starts: UnsafeBufferPointer<UInt32>

    package static let bucketBits = 14
    /// How much of the text before counts as around the reading
    private static let contextLength = 20
    /// The cost a weight of 1 stands for
    package static let unit: Int32 = 25

    /// `starts` for some ascending keys
    package static func starts(of keys: [UInt32]) -> [UInt32] {
        var starts = [UInt32](repeating: 0, count: 1 << bucketBits + 1)
        for key in keys { starts[Int(key >> (32 - UInt32(bucketBits))) + 1] += 1 }
        for index in 1..<starts.count { starts[index] += starts[index - 1] }
        return starts
    }

    /// How much cheaper the features make `text`, coming after `context`
    func bonus(of text: [UInt16], after context: [UInt16]) -> Int32 {
        guard !keys.isEmpty else { return 0 }
        var sum: Int32 = 0
        Self.forEachFeature(of: text, after: context) { sum += weight(of: $0) }
        return sum * Self.unit
    }

    private func weight(of key: UInt32) -> Int32 {
        let bucket = Int(key >> (32 - UInt32(Self.bucketBits)))
        var low = Int(starts[bucket])
        var high = Int(starts[bucket + 1])
        while low < high {
            let middle = (low + high) / 2
            if keys[middle] < key { low = middle + 1 } else { high = middle }
        }
        return low < Int(starts[bucket + 1]) && keys[low] == key ? Int32(weights[low]) : 0
    }

    // MARK: - Features

    private enum Kind: UInt32 {
        case wordAndKana = 1, wordAndTwoKana, kanaBefore, wordBefore, wordAndKanaBefore, kanaAfterCharacter, kana, wordBeforeNumber
        case wordAndThreeKana
    }

    private enum CharacterClass {
        case hiragana, katakana, kanji, other, symbol

        init(_ unit: UInt16) {
            switch unit {
            case 0x3041...0x309F: self = .hiragana
            case 0x30A1...0x30FF: self = .katakana
            case 0x4E00...0x9FFF, 0x3005: self = .kanji
            case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, 0xFF10...0xFF19, 0xFF21...0xFF3A, 0xFF41...0xFF5A: self = .other
            default: self = .symbol
            }
        }
    }

    private static func isDigit(_ unit: UInt16) -> Bool { (0x30...0x39).contains(unit) || (0xFF10...0xFF19).contains(unit) }

    private struct Run {
        var word: Range<Int>
        var kana: Range<Int>
    }

    /// Calls `body` with the key of each feature that has a character of `text` in it. `onlyPairs` leaves out those that say
    /// little more than how common a word is
    package static func forEachFeature(
        of text: [UInt16], after context: [UInt16], onlyPairs: Bool = false, _ body: (UInt32) -> Void
    ) {
        let context = Array(context.suffix(contextLength))
        let units = context + text
        var runs = [Run(word: 0..<0, kana: 0..<0)]
        var start = 0
        while start < units.count {
            let kind = CharacterClass(units[start])
            var end = start + 1
            while end < units.count, CharacterClass(units[end]) == kind { end += 1 }
            if kind == .hiragana {
                runs[runs.count - 1].kana = start..<end
            } else {
                runs.append(Run(word: start..<end, kana: end..<end))
            }
            start = end
        }

        func key(_ kind: Kind, _ parts: Range<Int>...) -> UInt32 {
            var hash: UInt64 = 0xCBF2_9CE4_8422_2325 ^ UInt64(kind.rawValue)
            for part in parts {
                var isNumber = false
                for index in part {
                    // What follows a number has little to do with which one it is
                    let isDigit = Self.isDigit(units[index])
                    if !(isDigit && isNumber) { hash = (hash ^ (isDigit ? 0x30 : UInt64(units[index]))) &* 0x100_0000_01B3 }
                    isNumber = isDigit
                }
                hash = (hash ^ 0x1_0000) &* 0x100_0000_01B3
            }
            hash = (hash ^ hash >> 32) &* 0x9E37_79B9_7F4A_7C15
            return UInt32(truncatingIfNeeded: hash >> 32)
        }
        for index in runs.indices {
            let (word, kana) = (runs[index].word, runs[index].kana)
            if !word.isEmpty, word.upperBound > context.count {
                if !onlyPairs { body(key(.wordAndKana, word, kana.prefix(1))) }
                if kana.count > 1 { body(key(.wordAndTwoKana, word, kana.prefix(2))) }
                if kana.count > 2 { body(key(.wordAndThreeKana, word, kana.prefix(3))) }
                let before = runs[index - 1]
                // The end of a compound says what it is
                let beforeWord = before.word.suffix(2)
                if !onlyPairs { body(key(.kanaBefore, before.kana.isEmpty ? beforeWord : before.kana.suffix(2), word)) }
                if !before.word.isEmpty {
                    body(key(.wordBefore, beforeWord, word))
                    body(key(.wordAndKanaBefore, beforeWord, before.kana.suffix(2), word))
                    // 米を2合, but 2号
                    if index >= 2, before.kana.isEmpty, before.word.allSatisfy({ Self.isDigit(units[$0]) }) {
                        body(key(.wordBeforeNumber, runs[index - 2].word.suffix(2), word))
                    }
                }
            }
            if kana.upperBound > context.count, !kana.isEmpty {
                if kana.count <= 6 { body(key(.kanaAfterCharacter, word.suffix(1), kana)) }
                body(key(.kana, kana.prefix(6)))
            }
        }
    }
}

extension Lattice {
    /// How much cheaper a word is when the text before the reading has it already: people go on about the same things
    private static let repeatedWordBonus: Int32 = 1_000

    /// How much dearer than the best path the others may be to be worth offering (measured with Evaluation/run.sh)
    static let farFromBest: Int32 = 2_500
    /// And those that only write a particle of the best path as another word: さすが2 for さすがに. 保守派 for 保守は is not that far
    private static let farFromParticle: Int32 = 1_200

    /// Leaves out what hardly anyone means: words pieced together (強は for 今日は) and particles turned into other words.
    /// A single word stays, however rare. `paths` come from `rankedPaths`
    func withoutUnlikely(_ paths: [Path]) -> [Path] {
        guard let best = paths.first else { return [] }
        let particles = Set(best.nodes.filter { nodes[$0].start > 0 && isCharacterAsTyped(nodes[$0]) }.map { nodes[$0].start })
        return paths.filter { path in
            let distance = path.cost - best.cost
            if path.nodes.count == 1 || distance < Self.farFromParticle { return true }
            guard distance < Self.farFromBest else { return false }
            return !path.nodes.contains { index in
                let node = nodes[index]
                return node.end == node.start + 1 && particles.contains(node.start) && !isCharacterAsTyped(node)
            }
        }
    }

    /// One hiragana written as it is
    private func isCharacterAsTyped(_ node: Node) -> Bool {
        guard node.end == node.start + 1, (0x3041...0x309F).contains(reading[Int(node.start)]) else { return false }
        var text: [UInt16] = []
        appendText(of: node, to: &text)
        return text == [reading[Int(node.start)]]
    }

    /// The cheapest ways to write the reading (`paths`), put in order with the words that go together and those written before
    func rankedPaths(limit: Int) -> [Path] {
        var paths = paths(limit: max(limit, 20))
        let line = line
        for index in paths.indices {
            paths[index].cost -= dictionary.wordPairs.bonus(of: paths[index].text, after: line)
            for node in paths[index].nodes where isInContext(nodes[node]) { paths[index].cost -= Self.repeatedWordBonus }
        }
        // Those that cost the same keep their order
        let order = paths.indices.sorted { (paths[$0].cost, $0) < (paths[$1].cost, $1) }
        return withoutWrongNumbers(order.map { paths[$0] }).prefix(limit).map { $0 }
    }

    /// Leaves out the paths that cut a number wrong: 2十五日, and 二重5日 when 二十五日 is likelier. All of them if there is nothing else
    private func withoutWrongNumbers(_ paths: [Path]) -> [Path] {
        let sound = paths.filter { !Rewrites.hasMixedNumber($0.text) }
        // Three words or more with a counter are a number, even if something learned or written before makes 2重5日 cheaper
        guard let best = sound.first(where: hasSpelledNumber) ?? sound.first else { return paths }
        let numbers = Rewrites.numbersToKeep(in: best.text) + best.nodes.compactMap { index in
            nodes[index].word == Node.number ? SpelledPhrase(reading(of: nodes[index])).map { [$0.digits, $0.kanji] } : nil
        }
        guard !numbers.isEmpty else { return sound }
        return [best] + sound.filter { path in
            path.text != best.text && Rewrites.has(numbers, path.text)
        }
    }

    private func hasSpelledNumber(_ path: Path) -> Bool {
        guard path.nodes.contains(where: { nodes[$0].word == Node.number }) else { return false }
        var text: [UInt16] = []
        var isAfterNumber = false
        for index in path.nodes {
            let start = text.count
            appendText(of: nodes[index], to: &text)
            if isAfterNumber, start < text.count, Rewrites.isCounter(text[start]) { return true }
            isAfterNumber = nodes[index].word == Node.number
        }
        return false
    }

    /// The text before the reading on the same line, for the words that go together. Some apps have a line break or
    /// characters that cannot be seen in an empty field
    private var line: [UInt16] {
        let start = context.lastIndex { [0x0A, 0x0D, 0x2028, 0x2029].contains($0) }.map { $0 + 1 } ?? 0
        let line = context[start...]
        return line.allSatisfy(Self.isBlank) ? [] : Array(line)
    }

    private static func isBlank(_ unit: UInt16) -> Bool {
        unit <= 0x20 || unit == 0xA0 || unit == 0x3000 || (0x200B...0x200F).contains(unit) || unit == 0x2060 || unit == 0xFEFF || unit == 0xFFFC
    }

    /// Whether the text before the reading has a word. Words in hiragana are everywhere, so they do not count
    private func isInContext(_ node: Node) -> Bool {
        guard node.word != Node.passthrough else { return false }
        var text: [UInt16] = []
        appendText(of: node, to: &text)
        guard context.count >= text.count, text.contains(where: { !(0x3041...0x309F).contains($0) }) else { return false }
        return (0...context.count - text.count).contains { context[$0..<$0 + text.count].elementsEqual(text) }
    }
}

extension ConversionDictionary {
    /// The cheapest ways to write a reading coming after `context`, without the words that go together. For training them
    package func unrankedTexts(for reading: String, after context: String, limit: Int) -> [(text: [UInt16], cost: Int32)] {
        var lattice = Lattice(dictionary: self, context: Array(context.utf16.suffix(Lattice.contextLength)))
        lattice.setReading(Array(reading.utf16))
        return lattice.paths(limit: limit).map { ($0.text, $0.cost) }
    }
}
