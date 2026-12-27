/// What the user chose so far: the words, each with the word before it, and the texts for whole readings.
///
/// It holds what the user typed, so keep it only where the user expects it. Save it with `Codable`.
public struct ConversionHistory: Codable, Equatable, Sendable {
    /// Parts of speech are kept as ids of the dictionary, so a word is looked up again by its reading and text when the
    /// dictionary changed
    struct Word: Hashable, Sendable {
        var reading: String
        var text: String
        var left: UInt16
        var right: UInt16
        /// Not in the dictionary: the user chose the reading in katakana, for example
        var isNew = false
    }

    struct Pair: Hashable, Sendable {
        var previous: Word
        var word: Word
    }

    struct Use: Equatable, Sendable {
        /// When it was last chosen, in `clock`
        var time: UInt32
        /// The user once chose it over the word that came first
        var isCorrection: Bool
    }

    private(set) var words: [Word: Use] = [:]
    /// When each was last chosen, in `clock`
    private(set) var pairs: [Pair: UInt32] = [:]
    /// The texts chosen for whole readings, the latest last
    private(set) var texts: [String: [String]] = [:]
    private var textTimes: [String: UInt32] = [:]
    /// How many times each reading was typed, if more than once
    private var textCounts: [String: UInt32] = [:]
    private var clock: UInt32 = 0

    public init() {}

    public var isEmpty: Bool { clock == 0 }

    mutating func add(words newWords: [Word], corrections: Set<Word>, pairs newPairs: [Pair], text: String, for reading: String) {
        clock += 1
        for word in newWords {
            words[word] = Use(time: clock, isCorrection: corrections.contains(word) || words[word]?.isCorrection == true)
        }
        for pair in newPairs { pairs[pair] = clock }
        if textTimes[reading] != nil { textCounts[reading, default: 1] += 1 }
        texts[reading, default: []].removeAll { $0 == text }
        texts[reading, default: []].append(text)
        if texts[reading]!.count > 3 { texts[reading]!.removeFirst() }
        textTimes[reading] = clock

        Self.dropOldest(of: &words, over: 5_000, time: \.time)
        Self.dropOldest(of: &pairs, over: 10_000, time: \.self)
        if Self.dropOldest(of: &textTimes, over: 5_000, time: \.self) {
            texts = texts.filter { textTimes[$0.key] != nil }
            textCounts = textCounts.filter { textTimes[$0.key] != nil }
        }
    }

    /// How things were before a use was added, to take it back
    struct Before: Sendable {
        fileprivate var words: [Word: Use?] = [:]
        fileprivate var pairs: [Pair: UInt32?] = [:]
        fileprivate var reading: String
        fileprivate var texts: [String]?
        fileprivate var textTime: UInt32?
        fileprivate var textCount: UInt32?
        fileprivate var clock: UInt32
    }

    func before(words: [Word], pairs: [Pair], for reading: String) -> Before {
        var before = Before(
            reading: reading, texts: texts[reading], textTime: textTimes[reading], textCount: textCounts[reading], clock: clock)
        for word in words { before.words[word] = .some(self.words[word]) }
        for pair in pairs { before.pairs[pair] = .some(self.pairs[pair]) }
        return before
    }

    /// Only for the last use added
    mutating func restore(_ before: Before) {
        for (word, use) in before.words { words[word] = use }
        for (pair, time) in before.pairs { pairs[pair] = time }
        texts[before.reading] = before.texts
        textTimes[before.reading] = before.textTime
        textCounts[before.reading] = before.textCount
        clock = before.clock
    }

    /// The texts chosen for readings that begin with a reading and go on, the latest first.
    /// A sentence typed once is not likely to be typed again from its first few characters, so half of it has to be there
    func texts(beginningWith prefix: String) -> [(reading: String, text: String)] {
        textTimes.filter { $0.key.utf16.count > prefix.utf16.count && $0.key.hasPrefix(prefix) }
            .filter { prefix.utf16.count * 2 >= $0.key.utf16.count || textCounts[$0.key, default: 1] > 1 }.sorted { $0.value > $1.value }
            .compactMap { item in texts[item.key]?.last.map { (item.key, $0) } }
    }

    /// Drops a tenth at a time, so that it is not done at every word
    @discardableResult
    private static func dropOldest<Key, Value>(of items: inout [Key: Value], over limit: Int, time: KeyPath<Value, UInt32>) -> Bool {
        guard items.count > limit else { return false }
        let oldest = items.values.map { $0[keyPath: time] }.sorted()[limit / 10]
        items = items.filter { $0.value[keyPath: time] > oldest }
        return true
    }
}

/// Saved as columns, with the pairs pointing at the words, to stay small
extension ConversionHistory {
    private struct Saved: Codable {
        var clock: UInt32
        // Every word, also those only in a pair (which have no time)
        var readings: [String] = []
        var texts: [String] = []
        var lefts: [UInt16] = []
        var rights: [UInt16] = []
        var isNew: [Bool] = []
        var times: [UInt32] = []
        var isCorrection: [Bool] = []
        /// The previous word, the word and the time, one after another
        var pairs: [UInt32] = []
        var chosen: [String: [String]] = [:]
        var chosenTimes: [String: UInt32] = [:]
        /// Not in files saved by earlier versions
        var chosenCounts: [String: UInt32]?
    }

    public init(from decoder: any Decoder) throws {
        let saved = try Saved(from: decoder)
        let count = saved.readings.count
        guard [saved.texts.count, saved.lefts.count, saved.rights.count, saved.isNew.count, saved.times.count, saved.isCorrection.count]
            .allSatisfy({ $0 == count }), saved.pairs.count % 3 == 0
        else { throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "uneven columns")) }
        clock = saved.clock
        let all = (0..<count).map {
            Word(
                reading: saved.readings[$0], text: saved.texts[$0], left: saved.lefts[$0], right: saved.rights[$0],
                isNew: saved.isNew[$0])
        }
        for (index, word) in all.enumerated() where saved.times[index] > 0 {
            words[word] = Use(time: saved.times[index], isCorrection: saved.isCorrection[index])
        }
        for index in stride(from: 0, to: saved.pairs.count, by: 3) {
            let (previous, word) = (Int(saved.pairs[index]), Int(saved.pairs[index + 1]))
            guard previous < count, word < count else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "a pair of no words"))
            }
            pairs[Pair(previous: all[previous], word: all[word])] = saved.pairs[index + 2]
        }
        texts = saved.chosen.filter { saved.chosenTimes[$0.key] != nil }
        textTimes = saved.chosenTimes.filter { saved.chosen[$0.key] != nil }
        textCounts = (saved.chosenCounts ?? [:]).filter { saved.chosenTimes[$0.key] != nil }
    }

    public func encode(to encoder: any Encoder) throws {
        var saved = Saved(clock: clock, chosen: texts, chosenTimes: textTimes, chosenCounts: textCounts)
        var indexes: [Word: UInt32] = [:]
        func index(of word: Word) -> UInt32 {
            if let index = indexes[word] { return index }
            let index = UInt32(saved.readings.count)
            indexes[word] = index
            saved.readings.append(word.reading)
            saved.texts.append(word.text)
            saved.lefts.append(word.left)
            saved.rights.append(word.right)
            saved.isNew.append(word.isNew)
            saved.times.append(words[word]?.time ?? 0)
            saved.isCorrection.append(words[word]?.isCorrection ?? false)
            return index
        }
        for word in words.keys { _ = index(of: word) }
        for (pair, time) in pairs { saved.pairs += [index(of: pair.previous), index(of: pair.word), time] }
        try saved.encode(to: encoder)
    }
}

/// The history, arranged for looking up the words of a lattice
struct HistoryIndex {
    // Larger bonuses bring learned words up where they do not belong (measured with Evaluation/run.sh)

    /// How much cheaper a word becomes once chosen. Half as much when another word was chosen later for its reading
    private static func bonus(isCorrection: Bool) -> Int32 { isCorrection ? 900 : 300 }
    /// How much cheaper it becomes right after the word it was chosen after
    static let pairBonus: Int32 = 1_500

    typealias Word = ConversionHistory.Word

    private var bonuses: [Int32: Int32] = [:]
    /// The learned words of each reading
    private var words: [String: Set<Word>] = [:]
    /// The words each word was chosen after, by their ids in the lattice and their texts
    private var previous: [Int32: [(word: Int32, text: [UInt16])]] = [:]

    init() {}

    init(_ history: ConversionHistory, ids: (Word) -> [Int32]) {
        add(words: Array(history.words.keys), pairs: Array(history.pairs.keys), of: history, ids: ids)
    }

    /// Take over what was added to the history. `ids` gives the ids of a word in the lattice, none if there is no such word any more
    mutating func add(words newWords: [Word], pairs: [ConversionHistory.Pair], of history: ConversionHistory, ids: (Word) -> [Int32]) {
        for word in newWords { words[word.reading, default: []].insert(word) }
        for reading in Set(newWords.map(\.reading)) {
            let uses = words[reading]!.compactMap { word in history.words[word].map { (word, $0) } }
            let latest = uses.map(\.1.time).max()
            for (word, use) in uses {
                let bonus = Self.bonus(isCorrection: use.isCorrection)
                for id in ids(word) { bonuses[id] = use.time == latest ? bonus : bonus / 2 }
            }
        }
        for pair in pairs {
            let befores = ids(pair.previous).map { (word: $0, text: Array(pair.previous.text.utf16)) }
            for id in ids(pair.word) {
                for before in befores where pairBonus(previous: before.word, word: id) == 0 { previous[id, default: []].append(before) }
            }
        }
    }

    /// The words learned that begin with a reading and go on, the latest first
    func words(beginningWith prefix: String, of history: ConversionHistory) -> [Word] {
        words.filter { $0.key.utf16.count > prefix.utf16.count && $0.key.hasPrefix(prefix) }.flatMap(\.value)
            .sorted { (history.words[$0]?.time ?? 0, $0.text) > (history.words[$1]?.time ?? 0, $1.text) }
    }

    func bonus(of word: Int32) -> Int32 { bonuses[word] ?? 0 }

    func previousWords(of word: Int32) -> [(word: Int32, text: [UInt16])]? { previous[word] }

    func pairBonus(previous first: Int32, word: Int32) -> Int32 {
        previous[word]?.contains { $0.word == first } == true ? Self.pairBonus : 0
    }

    /// The bonus of a word at the start of the reading, from the text before it
    func pairBonus(context: [UInt16], word: Int32) -> Int32 {
        guard !context.isEmpty, let words = previous[word] else { return 0 }
        return words.contains { context.suffix($0.text.count).elementsEqual($0.text) } ? Self.pairBonus : 0
    }
}
