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
    package static let contextLength = 60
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

    private enum Kind: UInt64 {
        case wordAndKana = 1, wordAndTwoKana, kanaBefore, wordBefore, wordAndKanaBefore, kanaAfterCharacter, kana, secondWordBefore
        case wordAndThreeKana, longKanaBefore, kanaAround, near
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

    /// 一二三四五六七八九十百千万億
    private static let kanjiNumbers = UnitSet("一二三四五六七八九十百千万億".utf16)
    private static let one = "一".utf16.first!
    private static let numberMarks = UnitSet(".,:．，：".utf16)
    /// As in Training/prepare.py
    private static let counters = UnitSet("人年月日時分階本枚個円回度歳つ秒畳泊番週点冊匹割名席軒台件位代倍号段章杯頭通着社".utf16)

    /// A number with a counter is the same as any other: 三十分, 30分 and 5分 become 0分. 一番 and 一部 are words of their own
    package static func withoutNumbers(_ text: [UInt16]) -> [UInt16] {
        guard text.contains(where: { isDigit($0) || kanjiNumbers.contains($0) }) else { return text }
        var result: [UInt16] = []
        var index = 0
        while index < text.count {
            guard isDigit(text[index]) || kanjiNumbers.contains(text[index]) else {
                result.append(text[index])
                index += 1
                continue
            }
            var end = index + 1
            while end < text.count {
                // 2.5, 1,000 and 12:30 are one number
                let isInside = isDigit(text[end - 1]) && end + 1 < text.count && numberMarks.contains(text[end]) && isDigit(text[end + 1])
                guard isInside || isDigit(text[end]) || kanjiNumbers.contains(text[end]) else { break }
                end += 1
            }
            let isNumber = isDigit(text[index]) || end - index > 1 || text[index] != one && end < text.count && counters.contains(text[end])
            if isNumber { result.append(0x30) } else { result += text[index..<end] }
            index = end
        }
        return result
    }

    /// What a sentence is about: words of kanji cut into pairs of characters, and words of katakana
    private struct Topic {
        var hash: UInt64
        var end: Int
    }
    private static let longestTopicDistance = 60

    /// Calls `body` with the key of each feature that has a character of `text` in it
    package static func forEachFeature(of text: [UInt16], after context: [UInt16], _ body: (UInt32) -> Void) {
        let context = withoutNumbers(Array(context.suffix(contextLength)))
        let units = context + withoutNumbers(text)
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

        func add(_ part: Range<Int>, to hash: UInt64) -> UInt64 {
            var hash = hash
            for index in part { hash = (hash ^ UInt64(units[index])) &* 0x100_0000_01B3 }
            return (hash ^ 0x1_0000) &* 0x100_0000_01B3
        }
        func finish(_ hash: UInt64) -> UInt32 {
            let hash = (hash ^ hash >> 32) &* 0x9E37_79B9_7F4A_7C15
            return UInt32(truncatingIfNeeded: hash >> 32)
        }
        let seed: UInt64 = 0xCBF2_9CE4_8422_2325
        func key(_ kind: Kind, _ parts: Range<Int>...) -> UInt32 {
            var hash = seed ^ kind.rawValue
            for part in parts { hash = add(part, to: hash) }
            return finish(hash)
        }
        for index in runs.indices {
            let (word, kana) = (runs[index].word, runs[index].kana)
            if !word.isEmpty, word.upperBound > context.count {
                body(key(.wordAndKana, word, kana.prefix(1)))
                if kana.count > 1 { body(key(.wordAndTwoKana, word, kana.prefix(2))) }
                if kana.count > 2 { body(key(.wordAndThreeKana, word, kana.prefix(3))) }
                let before = runs[index - 1]
                // The end of a compound says what it is
                let beforeWord = before.word.suffix(2)
                body(key(.kanaBefore, before.kana.isEmpty ? beforeWord : before.kana.suffix(2), word))
                if before.kana.count > 2 { body(key(.longKanaBefore, before.kana.suffix(4), word)) }
                if !before.kana.isEmpty, !kana.isEmpty { body(key(.kanaAround, before.kana.suffix(1), word, kana.prefix(1))) }
                if !before.word.isEmpty {
                    body(key(.wordBefore, beforeWord, word))
                    body(key(.wordAndKanaBefore, beforeWord, before.kana.suffix(2), word))
                    // 米を2合, but 2号
                    if index >= 2, !runs[index - 2].word.isEmpty { body(key(.secondWordBefore, runs[index - 2].word.suffix(2), word)) }
                }
            }
            if kana.upperBound > context.count, !kana.isEmpty {
                if kana.count <= 6 { body(key(.kanaAfterCharacter, word.suffix(1), kana)) }
                body(key(.kana, kana.prefix(6)))
            }
        }

        // Words anywhere near: 池 and 鯉
        var topics: [Topic] = []
        topics.reserveCapacity(32)
        for run in runs.dropFirst() where !run.word.isEmpty {
            switch CharacterClass(units[run.word.lowerBound]) {
            case .kanji where run.word.count > 2:
                for start in run.word.dropLast() { topics.append(Topic(hash: add(start..<(start + 2), to: seed ^ Kind.near.rawValue), end: start + 2)) }
            case .kanji, .katakana: topics.append(Topic(hash: add(run.word, to: seed ^ Kind.near.rawValue), end: run.word.upperBound))
            default: continue
            }
        }
        for (index, topic) in topics.enumerated() where topic.end > context.count {
            for other in topics[..<index] where topic.end - other.end <= longestTopicDistance {
                body(finish(other.hash &* 0x9E37_79B9_7F4A_7C15 ^ topic.hash))
            }
        }
    }
}

extension Lattice {
    /// How much cheaper a word is when the text before the reading has it already: people go on about the same things
    private static let repeatedWordBonus: Int32 = 1_000

    /// How much dearer than the best path the others may be to be worth offering (measured with Evaluation/run.sh).
    /// The statistics set them further apart
    private var farFromBest: Int32 { dictionary.statistics == nil ? 2_500 : 3_500 }
    /// And those that only write a particle of the best path as another word: さすが2 for さすがに. 保守派 for 保守は is not that far
    private var farFromParticle: Int32 { dictionary.statistics == nil ? 1_200 : 1_700 }

    /// Leaves out what hardly anyone means: words pieced together (強は for 今日は) and particles turned into other words.
    /// A single word stays, however rare. `paths` come from `rankedPaths`
    func withoutUnlikely(_ paths: [Path]) -> [Path] {
        guard let best = paths.first else { return [] }
        let particles = Set(best.nodes.filter { nodes[$0].start > 0 && isCharacterAsTyped(nodes[$0]) }.map { nodes[$0].start })
        return paths.filter { path in
            let distance = path.cost - best.cost
            if path.nodes.count == 1 || distance < farFromParticle { return true }
            guard distance < farFromBest else { return false }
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

    /// Paths with a word this much dearer than the cheapest may still win with the words that go together
    private static let farFromCheapest: Int32 = 3_500
    private static let firstPaths = 10
    private static let triedChanges = 40
    private static let rounds = 2

    /// The ways to write the reading, put in order with the words that go together and those written before.
    ///
    /// Starts from the cheapest (`paths`). A long reading has several words to choose, and the cheapest paths are not enough for
    /// every combination. So the best of them is then changed one word at a time, keeping each change that makes it better
    func rankedPaths(limit: Int) -> [Path] {
        var paths = paths(limit: max(limit, Self.firstPaths))
        guard !paths.isEmpty else { return [] }
        let line = line
        let scorer = dictionary.statistics.map { Statistics.Scorer($0, after: line, count: reading.count) }
        func rank(_ path: inout Path) {
            path.cost -= dictionary.wordPairs.bonus(of: path.text, after: line)
            if let scorer {
                // A word of the user's is not worse for being in no statistics
                let cost = scorer.cost(of: path.text)
                path.cost += path.nodes.contains { isUserWord(nodes[$0]) } ? min(cost, scorer.cost(of: textWithoutUserWords(of: path))) : cost
            }
            for node in path.nodes where isInContext(nodes[node]) { path.cost -= Self.repeatedWordBonus }
        }
        let cheapest = paths[0]
        for index in paths.indices { rank(&paths[index]) }
        var texts = Set(paths.map(\.text))
        if !dictionary.wordPairs.keys.isEmpty || scorer != nil {
            var best = paths.min { $0.cost < $1.cost }!
            let changes = changes(of: cheapest)
            var isChanged = true
            for _ in 0..<Self.rounds where isChanged {
                isChanged = false
                for change in changes {
                    guard var path = applying(change, to: best), texts.insert(path.text).inserted else { continue }
                    rank(&path)
                    paths.append(path)
                    if path.cost < best.cost { (best, isChanged) = (path, true) }
                }
            }
        }
        // Those that cost the same keep their order
        let order = paths.indices.sorted { (paths[$0].cost, $0) < (paths[$1].cost, $1) }
        return withoutWrongNumbers(order.map { paths[$0] }).prefix(limit).map { $0 }
    }

    private func isUserWord(_ node: Node) -> Bool { node.word <= Node.firstUserWord && node.word > Node.number }

    private func textWithoutUserWords(of path: Path) -> [UInt16] {
        var text: [UInt16] = []
        for index in path.nodes {
            if isUserWord(nodes[index]) { text.append(Statistics.Scorer.userWord) } else { appendText(of: nodes[index], to: &text) }
        }
        return text
    }

    private struct Change {
        var start: Int32
        var end: Int32
        var words: ArraySlice<Int>
    }

    /// What is different in the cheapest paths through each of the other words
    private func changes(of cheapest: Path) -> [Change] {
        var tails = TailCosts(of: self)
        let limit = cheapest.cost + Self.farFromCheapest
        var changes: [(change: Change, cost: Int32)] = []
        var seen = Set<[Int]>()
        for index in nodes.indices where !cheapest.nodes.contains(index) {
            guard let path = tails.path(through: index, limit: limit) else { continue }
            let before = zip(path, cheapest.nodes).prefix { $0 == $1 }.count
            let after = zip(path.reversed(), cheapest.nodes.reversed()).prefix { $0 == $1 }.count
            let words = path[before..<max(before, path.count - after)]
            guard let first = words.first, let last = words.last, seen.insert(Array(words)).inserted else { continue }
            let node = nodes[index]
            changes.append((Change(start: nodes[first].start, end: nodes[last].end, words: words), node.pathCost + tails.cost(from: Int(node.end), right: node.right)))
        }
        return changes.sorted { $0.cost < $1.cost }.prefix(Self.triedChanges).map(\.change)
    }

    /// A path with some of its words changed, or nil if it has no words that end where the change begins and ends
    private func applying(_ change: Change, to path: Path) -> Path? {
        guard let first = path.nodes.firstIndex(where: { nodes[$0].start == change.start }),
            let last = path.nodes.firstIndex(where: { nodes[$0].end == change.end }), first <= last else { return nil }
        let words = path.nodes[..<first] + change.words + path.nodes[(last + 1)...]
        var new = Path(nodes: Array(words), text: [], cost: 0)
        var previous: Node?
        for index in words {
            let node = nodes[index]
            new.cost += transitionCost(from: previous, to: node) + node.wordCost
            appendText(of: node, to: &new.text)
            previous = node
        }
        new.cost += endCost(right: previous!.right)
        return new
    }

    /// Leaves out the paths that cut a number wrong: 2十五日, and 二重5日 when 二十五日 is likelier. All of them if there is nothing else
    private func withoutWrongNumbers(_ paths: [Path]) -> [Path] {
        let sound = paths.filter { !Rewrites.hasMixedNumber($0.text) }
        // Three words or more with a counter are a number, even if something learned or written before makes 2重5日 cheaper
        guard let best = sound.first(where: hasSpelledNumber) ?? sound.first else { return paths }
        let numbers = Rewrites.numbersToKeep(in: best.text) + best.nodes.compactMap { index in
            // 5.2 may as well be 5点に
            nodes[index].word == Node.number
                ? SpelledPhrase(reading(of: nodes[index])).flatMap { ($0.cost ?? .max) <= SpelledPhrase.certainCost ? [$0.digits, $0.kanji] : nil } : nil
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
        return (statistics == nil ? lattice.paths(limit: limit) : lattice.rankedPaths(limit: limit)).map { ($0.text, $0.cost) }
    }
}
