/// The words that can make up a reading, arranged by where they end.
///
/// A column holds the words ending at one position and the cheapest way to reach each of them. It depends only on the
/// characters before that position, so typing a character adds one column and deleting one drops the last column.
struct Lattice {
    struct Node {
        /// The word covers reading[start..<end]
        var start: Int32
        var end: Int32
        /// The word in the dictionary, `passthrough` for characters used as they are, or a word of the user (`firstUserWord` and below)
        var word: Int32
        var left: UInt16
        var right: UInt16
        var wordCost: Int32
        /// The cost of the cheapest path from the start of the text through this word
        var pathCost: Int32
        /// The word before this one on that path, or -1 at the start of the text
        var previous: Int32
        /// The word reads differently from what was typed
        var isCorrected = false

        static let passthrough: Int32 = -1
        /// Characters that make up a word in katakana that is in no dictionary
        static let katakana = Int32.min
        /// A number spelled out: 二十五 for にじゅうご, or a `SpelledPhrase`
        static let number = Int32.min + 1
        /// Words from the user's dictionary count down from here
        static let firstUserWord: Int32 = -2
    }

    private static let longestKatakana = 12
    /// Dear enough for words of the dictionary to win whenever they make up the reading
    private static let katakanaCost: Int32 = 4_000
    private static let katakanaCharacterCost: Int32 = 2_000

    /// さんぜんさんびゃくさんじゅうさん
    private static let longestNumber = 20

    private struct Cursor {
        var start: Int32
        var node: UInt32
        /// How many characters on the way are not the ones typed
        var corrections: Int32 = 0
    }

    private struct UserCursor {
        var start: Int32
        var node: Int32
    }

    /// The cheapest word with each right id among those ending at a position: all that the next words need to know
    private struct Exit {
        var right: UInt16
        var cost: Int32
        var node: Int32
    }

    private struct Column {
        var nodeEnd: Int
        /// The words that started earlier and may still go on past this position
        var cursors: [Cursor]
        var userCursors: [UserCursor] = []
        var exits: [Exit] = []
        /// For each left id, the cheapest exit to it (filled in when first asked for)
        var entries: [UInt16: (cost: Int32, node: Int32)] = [:]
    }

    let dictionary: ConversionDictionary
    let userDictionary: UserDictionary
    let history: HistoryIndex
    /// The text before the reading
    let context: [UInt16]
    /// Also lets words match with marks left out (Corrections)
    let corrects: Bool
    /// How much of the text before the reading matters
    static let contextLength = 300
    /// What the reading can go on from, besides starting anew
    private let endings: [ConversionDictionary.Ending]
    private(set) var reading: [UInt16] = []
    private(set) var nodes: [Node] = []
    private var columns: [Column]

    init(
        dictionary: ConversionDictionary, userDictionary: UserDictionary = UserDictionary(),
        history: HistoryIndex = HistoryIndex(), context: [UInt16] = [],
        corrects: Bool = false
    ) {
        self.dictionary = dictionary
        self.userDictionary = userDictionary
        self.history = history
        self.context = context
        self.corrects = corrects
        endings = dictionary.endings(of: context)
        columns = [Column(nodeEnd: 0, cursors: [], exits: [Exit(right: 0, cost: 0, node: -1)])]
    }

    /// Change the reading, keeping the columns for the part that is the same
    mutating func setReading(_ new: [UInt16]) {
        let common = zip(reading, new).prefix { $0 == $1 }.count
        if common < reading.count {
            reading.removeSubrange(common...)
            columns.removeSubrange((common + 1)...)
            nodes.removeSubrange(columns[common].nodeEnd...)
        }
        for unit in new[common...] { append(unit) }
    }

    /// The indexes of the words ending at a position
    func nodes(endingAt end: Int) -> Range<Int> {
        end == 0 ? 0..<0 : columns[end - 1].nodeEnd..<columns[end].nodeEnd
    }

    private mutating func append(_ unit: UInt16) {
        let end = reading.count + 1
        reading.append(unit)
        let code = KanaCode.encode(unit)

        var cursors: [Cursor] = []
        func follow(_ cursor: Cursor) {
            cursors.append(cursor)
            guard let words = dictionary.words(at: cursor.node) else { return }
            for word in words.start..<words.end {
                add(
                    start: Int(cursor.start), end: end, word: Int32(word), left: dictionary.leftID(ofWord: word),
                    right: dictionary.rightID(ofWord: word), cost: dictionary.cost(ofWord: word) + cursor.corrections * Corrections.cost,
                    isCorrected: cursor.corrections > 0)
            }
        }
        for cursor in columns[end - 1].cursors + [Cursor(start: Int32(end - 1), node: ConversionDictionary.root)] {
            if let node = dictionary.child(of: cursor.node, code: code) {
                follow(Cursor(start: cursor.start, node: node, corrections: cursor.corrections))
            }
            guard corrects, cursor.corrections < Corrections.limit else { continue }
            for other in Corrections.marked(unit) {
                guard let node = dictionary.child(of: cursor.node, code: KanaCode.encode(other)) else { continue }
                follow(Cursor(start: cursor.start, node: node, corrections: cursor.corrections + 1))
            }
        }
        var userCursors: [UserCursor] = []
        for cursor in columns[end - 1].userCursors + [UserCursor(start: Int32(end - 1), node: UserDictionary.root)] {
            guard let node = userDictionary.child(of: cursor.node, unit: unit) else { continue }
            userCursors.append(UserCursor(start: cursor.start, node: node))
            for index in userDictionary.entries(at: node) {
                let entry = userDictionary.entries[Int(index)]
                add(
                    start: Int(cursor.start), end: end, word: Node.firstUserWord - index, left: entry.pos, right: entry.pos,
                    cost: entry.cost)
            }
        }
        addPassthrough(end: end)
        addKatakana(end: end)
        addNumbers(end: end)

        var best: [UInt16: Exit] = [:]
        for index in columns[end - 1].nodeEnd..<nodes.count {
            let node = nodes[index]
            if let exit = best[node.right], exit.cost <= node.pathCost { continue }
            best[node.right] = Exit(right: node.right, cost: node.pathCost, node: Int32(index))
        }
        columns.append(
            Column(
                nodeEnd: nodes.count, cursors: cursors, userCursors: userCursors,
                exits: best.values.sorted { $0.cost < $1.cost }))
    }

    private mutating func add(start: Int, end: Int, word: Int32, left: UInt16, right: UInt16, cost: Int32, isCorrected: Bool = false) {
        if userDictionary.suppressesWords, isSuppressed(word, reading: isCorrected ? dictionary.reading(ofWord: Int(word))[...] : reading[start..<end]) { return }
        var entry = entry(at: start, left: left)
        let cost = cost - history.bonus(of: word)
        if start == 0 {
            entry.cost -= history.pairBonus(context: context, word: word)
        } else if let befores = history.previousWords(of: word) {
            for index in nodes(endingAt: start) where befores.contains(where: { $0.word == nodes[index].word }) {
                let before = nodes[index]
                let cost =
                    before.pathCost + transitionCost(right: before.right, left: left, position: start) - HistoryIndex.pairBonus
                if cost < entry.cost { entry = (cost, Int32(index)) }
            }
        }
        nodes.append(
            Node(
                start: Int32(start), end: Int32(end), word: word, left: left, right: right, wordCost: cost,
                pathCost: entry.cost + cost, previous: entry.node, isCorrected: isCorrected))
    }

    private func isSuppressed(_ word: Int32, reading: ArraySlice<UInt16>) -> Bool {
        guard word != Node.passthrough else { return false }
        var text: [UInt16] = []
        appendText(ofWord: word, reading: reading, to: &text)
        return userDictionary.suppresses(text, for: Array(reading))
    }

    /// The cheapest way to start a word with `left` at a position
    private mutating func entry(at position: Int, left: UInt16) -> (cost: Int32, node: Int32) {
        if let entry = columns[position].entries[left] { return entry }
        var best: (cost: Int32, node: Int32) = (.max, -1)
        // The cheapest first, and no connection costs less than nothing
        for exit in columns[position].exits where position == 0 || exit.cost < best.cost {
            let cost = exit.cost + transitionCost(right: exit.right, left: left, position: position)
            if cost < best.cost { best = (cost, exit.node) }
        }
        columns[position].entries[left] = best
        return best
    }

    /// The cost between two words that meet at a position
    func transitionCost(right: UInt16, left: UInt16, position: Int) -> Int32 {
        guard position == 0 else { return dictionary.connectionCost(right: right, left: left) }
        var least = dictionary.connectionCost(right: 0, left: left) + dictionary.startPenalty(left: left)
        for ending in endings { least = min(least, ending.cost + dictionary.connectionCost(right: ending.right, left: left)) }
        return least
    }

    /// The cost between two words that meet, or before the first word (`before` is nil), with what the user chose before
    func transitionCost(from before: Node?, to node: Node) -> Int32 {
        let cost = transitionCost(right: before?.right ?? 0, left: node.left, position: Int(node.start))
        guard let before else { return cost - history.pairBonus(context: context, word: node.word) }
        return cost - history.pairBonus(previous: before.word, word: node.word)
    }

    /// The start of the earliest word that may still go on at the end of the reading
    var earliestUnfinished: Int { columns[reading.count].cursors.lazy.map { Int($0.start) }.min() ?? reading.count }

    /// The cost of ending the text after a word
    func endCost(right: UInt16) -> Int32 {
        dictionary.connectionCost(right: right, left: 0) + dictionary.endPenalty(right: right)
    }

    // MARK: - Characters used as they are

    private enum CharacterClass {
        case number, latin, kana, symbol

        init(_ unit: UInt16) {
            switch unit {
            case 0x30...0x39, 0xFF10...0xFF19: self = .number
            case 0x41...0x5A, 0x61...0x7A, 0xFF21...0xFF3A, 0xFF41...0xFF5A: self = .latin
            case 0x3041...0x3096, 0x30A1...0x30FC, 0x4E00...0x9FFF: self = .kana
            default: self = .symbol
            }
        }
    }

    private mutating func addPassthrough(end: Int) {
        let kind = CharacterClass(reading[end - 1])
        let fallback = dictionary.fallbackPOS
        let pos = kind == .number ? fallback.number : kind == .symbol ? fallback.symbol : fallback.unknown
        // Digits and letters are one word as far as they go. The rest go one by one
        var start = end - 1
        if kind == .number || kind == .latin {
            while start > 0, CharacterClass(reading[start - 1]) == kind { start -= 1 }
        }
        let cost: Int32 = kind == .kana ? 20_000 : 3_000
        add(start: start, end: end, word: Node.passthrough, left: pos, right: pos, cost: cost)
    }

    // MARK: - Words in katakana

    /// Whether the character at a position is one that hardly any but foreign words have: ー, ぱ, and the small vowels of ふぁ or てぃ.
    /// くーばねてす is one word, not クーバ and 寝
    private func isForeign(at position: Int) -> Bool {
        switch reading[position] {
        case 0x30FC, 0x3071, 0x3074, 0x3077, 0x307A, 0x307D, 0x3094: true
        case 0x3041, 0x3043, 0x3045, 0x3047, 0x3049:
            position > 0 && Self.beforeSmallVowels.contains(reading[position - 1])
        default: false
        }
    }

    private static let beforeSmallVowels = Array("うくぐしじちつてとどふゔ".utf16)
    /// Small characters, ー, を and ん
    private static let neverFirst = Array("ーぁぃぅぇぉっゃゅょゎをん".utf16)

    private mutating func addKatakana(end: Int) {
        // A drawn-out adjective: さむーい
        if end >= 2, reading[(end - 2)..<end].elementsEqual("ーい".utf16) { return }
        let pos = dictionary.fallbackPOS.unknown
        var isForeign = false
        for start in (max(0, end - Self.longestKatakana)..<end).reversed() {
            let unit = reading[start]
            guard (0x3041...0x3096).contains(unit) || unit == 0x30FC else { return }
            isForeign = isForeign || self.isForeign(at: start)
            guard isForeign, end - start >= 3, !Self.neverFirst.contains(unit) else { continue }
            let cost = Self.katakanaCost + Self.katakanaCharacterCost * Int32(end - start)
            add(start: start, end: end, word: Node.katakana, left: pos, right: pos, cost: cost)
        }
    }

    // MARK: - Numbers spelled out

    private mutating func addNumbers(end: Int) {
        guard end >= 2, SpelledPhrase.canEnd(with: reading[end - 1]) else { return }
        let pos = dictionary.fallbackPOS
        for start in max(0, end - Self.longestNumber)...(end - 2) where SpelledPhrase.canBegin(with: reading[start]) {
            if let number = Rewrites.spelledNumber(reading[start..<end]) {
                guard number.isCertain else { continue }
                add(start: start, end: end, word: Node.number, left: pos.number, right: pos.number, cost: SpelledPhrase.certainCost)
            } else if let cost = SpelledPhrase(reading[start..<end])?.cost {
                add(start: start, end: end, word: Node.number, left: pos.number, right: pos.unknown, cost: cost)
            }
        }
    }

    // MARK: - Text

    func appendText(of node: Node, to text: inout [UInt16]) {
        appendText(ofWord: node.word, reading: self.reading(of: node), to: &text)
    }

    func reading(of node: Node) -> ArraySlice<UInt16> {
        node.isCorrected ? dictionary.reading(ofWord: Int(node.word))[...] : reading[Int(node.start)..<Int(node.end)]
    }

    /// The cost of the cheapest path through the whole reading
    var leastCost: Int32 {
        nodes(endingAt: reading.count).lazy.map { nodes[$0].pathCost + endCost(right: nodes[$0].right) }.min() ?? .max
    }

    private func appendText(ofWord word: Int32, reading: ArraySlice<UInt16>, to text: inout [UInt16]) {
        if word == Node.passthrough {
            text.append(contentsOf: reading)
        } else if word == Node.katakana {
            text.append(contentsOf: reading.map(katakana))
        } else if word == Node.number {
            if let number = Rewrites.spelledNumber(reading) {
                text.append(contentsOf: Rewrites.inKanji(number.value))
            } else if let phrase = SpelledPhrase(reading) {
                text.append(contentsOf: phrase.digits)
            }
        } else if word <= Node.firstUserWord {
            text.append(contentsOf: userDictionary.entries[Int(Node.firstUserWord - word)].text)
        } else {
            dictionary.appendSurface(ofWord: Int(word), reading: reading, to: &text)
        }
    }
}
