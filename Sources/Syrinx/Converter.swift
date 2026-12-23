/// A way to write a reading, or the beginning of it
public struct Candidate: Hashable, Sendable {
    public enum Kind: Sendable {
        /// Converted with the dictionary
        case conversion
        /// The reading itself, in hiragana or katakana
        case reading
        /// A symbol the reading is the name of, or that is like the one in it
        case symbol
    }

    public var text: String
    /// How many characters (UTF-16 units) of the reading the text stands for, from its beginning
    public var readingLength: Int
    public var kind: Kind
}

/// Converts readings in hiragana to text.
///
/// Give it the whole reading each time. What it worked out for the last one is kept, so typing or deleting at the end
/// costs only the difference. Not thread-safe.
public final class Converter {
    private let dictionary: ConversionDictionary
    private var lattice: Lattice

    public init(dictionary: ConversionDictionary) {
        self.dictionary = dictionary
        lattice = Lattice(dictionary: dictionary)
    }

    /// The words the user registered. Changing them makes the next conversion start over
    public var userWords: [UserWord] = [] {
        didSet { lattice = Lattice(dictionary: dictionary, userDictionary: UserDictionary(userWords, forms: dictionary.userForms)) }
    }

    /// Candidates for the whole reading (the user's shortcuts, then the best first), then for its first phrase, then the reading itself.
    /// Symbols for the whole reading come after a few conversions, or right after the reading when it is a symbol too
    public func candidates(for reading: String, limit: Int = 10) -> [Candidate] {
        let units = Array(reading.utf16)
        guard !units.isEmpty else { return [] }
        lattice.setReading(units)

        var candidates: [Candidate] = []
        var seen = Set<Candidate>()
        func add(_ text: [UInt16], length: Int, kind: Candidate.Kind = .conversion) {
            let candidate = Candidate(text: String(decoding: text, as: UTF16.self), readingLength: length, kind: kind)
            // The same text is not worth offering twice, whatever its kind
            var key = candidate
            key.kind = .conversion
            if seen.insert(key).inserted { candidates.append(candidate) }
        }

        for text in lattice.userDictionary.shortcuts(for: units) { add(text, length: units.count) }
        let paths = lattice.paths(limit: limit)
        let symbols = lattice.dictionary.symbols.symbols(for: units)
        let isSymbol = !units.contains { (0x3041...0x309F).contains($0) }
        // Enough to be seen, without pushing the other conversions of words like まる far back. 空 and the like for から come first
        var conversionsBeforeSymbols = min(isSymbol ? 1 : 3, paths.count)
        while !isSymbol, conversionsBeforeSymbols < paths.count, Self.isPlainWriting(paths[conversionsBeforeSymbols].text) {
            conversionsBeforeSymbols += 1
        }
        let earlySymbols = isSymbol ? symbols.texts.count : min(symbols.commonCount, 5)
        for path in paths.prefix(conversionsBeforeSymbols) { add(path.text, length: units.count) }
        for symbol in symbols.texts.prefix(earlySymbols) { add(symbol, length: units.count, kind: .symbol) }
        for path in paths.dropFirst(conversionsBeforeSymbols) { add(path.text, length: units.count) }
        // A single word: every way the dictionary writes it
        addWords(length: units.count, add: add)
        for symbol in symbols.texts.dropFirst(earlySymbols) { add(symbol, length: units.count, kind: .symbol) }
        for path in paths.prefix(3) {
            let phrase = firstPhrase(of: path)
            guard phrase.length < units.count else { continue }
            add(phrase.text, length: phrase.length)
            addWords(length: phrase.length, add: add)
        }
        add(units, length: units.count, kind: .reading)
        add(units.map(katakana), length: units.count, kind: .reading)
        return candidates
    }

    /// The best way to write the reading, leaving out shortcuts, so that the text begins with `prefix`, or nil if the dictionary has none
    public func bestText(for reading: String, beginningWith prefix: String = "") -> String? {
        lattice.setReading(Array(reading.utf16))
        return lattice.path(beginningWith: Array(prefix.utf16)).map { String(decoding: $0.text, as: UTF16.self) }
    }

    /// The best conversion cut into phrases (bunsetsu)
    public func phrases(for reading: String) -> [String] {
        lattice.setReading(Array(reading.utf16))
        guard let path = lattice.paths(limit: 1).first else { return [] }
        var phrases: [[UInt16]] = [[]]
        var previous: Lattice.Node?
        for index in path.nodes {
            let node = lattice.nodes[index]
            if let previous, dictionary.isPhraseBoundary(right: previous.right, left: node.left) { phrases.append([]) }
            lattice.appendText(of: node, to: &phrases[phrases.count - 1])
            previous = node
        }
        return phrases.map { String(decoding: $0, as: UTF16.self) }
    }

    /// A single kanji, or only hiragana or only katakana
    private static func isPlainWriting(_ text: [UInt16]) -> Bool {
        (text.count == 1 && (0x4E00...0x9FFF).contains(text[0]))
            || text.allSatisfy { (0x3041...0x309F).contains($0) || $0 == 0x30FC }
            || text.allSatisfy { (0x30A0...0x30FF).contains($0) }
    }

    private func firstPhrase(of path: Path) -> (text: [UInt16], length: Int) {
        var text: [UInt16] = []
        var previous: Lattice.Node?
        for index in path.nodes {
            let node = lattice.nodes[index]
            if let previous, dictionary.isPhraseBoundary(right: previous.right, left: node.left) { break }
            lattice.appendText(of: node, to: &text)
            previous = node
        }
        return (text, previous.map { Int($0.end) } ?? 0)
    }

    private func addWords(length: Int, add: ([UInt16], Int, Candidate.Kind) -> Void) {
        let words = lattice.nodes(endingAt: length).map { lattice.nodes[$0] }
            .filter { $0.start == 0 && $0.word != Lattice.Node.passthrough }
            .sorted { $0.pathCost < $1.pathCost }
        for word in words {
            var text: [UInt16] = []
            lattice.appendText(of: word, to: &text)
            add(text, length, .conversion)
        }
    }
}
