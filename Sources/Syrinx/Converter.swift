/// A way to write a reading, or the beginning of it
public struct Candidate: Hashable, Sendable {
    public enum Kind: Sendable {
        /// Converted with the dictionary
        case conversion
        /// The reading itself, in hiragana or katakana
        case reading
        /// A word whose reading goes on past what was typed
        case prediction
        /// A likelier reading than the one typed, with marks that were left out (か for が, つ for っ)
        case correction
        /// A symbol the reading is the name of, or that is like the one in it
        case symbol
        /// A number written another way: 25日 for 二十五日, 1,225 for 1225
        case number
        /// The date or time that the word stands for now: 12月25日 for 今日. Not to be learned, since it goes out of date
        case date
    }

    public var text: String
    /// What the text reads as. Longer than the part it stands for when it is a prediction
    public var reading: String
    /// How many characters (UTF-16 units) of the reading the text stands for, from its beginning
    public var readingLength: Int
    public var kind: Kind
}

/// A part of a conversion that can be converted on its own (bunsetsu): a word and the particles or endings after it
public struct Phrase: Hashable, Sendable {
    public var text: String
    /// The part of the reading it stands for
    public var reading: String
}

/// Converts readings in hiragana to text.
///
/// Give it the whole reading each time. What it worked out for the last one is kept, so typing or deleting at the end
/// costs only the difference. Not thread-safe.
public final class Converter {
    private let dictionary: ConversionDictionary
    private var userDictionary = UserDictionary()
    private var historyIndex = HistoryIndex()
    private var lattice: Lattice
    /// The same reading, with marks added to it
    private var correcting: Lattice?
    /// The last word learned, which the next one is learned together with
    private var lastWord: ConversionHistory.Word?
    /// How things were before the last text was learned
    private var beforeLast: (history: ConversionHistory.Before, lastWord: ConversionHistory.Word?)?

    public init(dictionary: ConversionDictionary) {
        self.dictionary = dictionary
        lattice = Lattice(dictionary: dictionary)
    }

    /// The words the user registered. Changing them makes the next conversion start over
    public var userWords: [UserWord] = [] {
        didSet { update() }
    }

    /// What was learned so far. Save it and set it again next time, or set an empty one to forget everything
    public var history: ConversionHistory {
        get { learned }
        set {
            learned = newValue
            lastWord = nil
            beforeLast = nil
            update()
        }
    }
    private var learned = ConversionHistory()

    private func update() {
        let newWords = learned.words.keys.filter(\.isNew).map { UserWord(reading: $0.reading, text: $0.text) }
        userDictionary = UserDictionary(userWords + newWords, forms: dictionary.userForms)
        historyIndex = HistoryIndex(learned, ids: ids)
        lattice = Lattice(dictionary: dictionary, userDictionary: userDictionary, history: historyIndex)
        correcting = nil
    }

    /// The ids in the lattice of a learned word
    private func ids(of word: ConversionHistory.Word) -> [Int32] {
        let reading = Array(word.reading.utf16)
        let text = Array(word.text.utf16)
        let entries = userDictionary.entries(for: reading).filter { userDictionary.entries[Int($0)].text == text }
            .map { Lattice.Node.firstUserWord - $0 }
        guard !word.isNew, let range = dictionary.words(for: reading) else { return entries }
        let words = (range.start..<range.end).filter { index in
            var surface: [UInt16] = []
            dictionary.appendSurface(ofWord: index, reading: reading[...], to: &surface)
            return surface == text
        }
        let same = words.filter { dictionary.leftID(ofWord: $0) == word.left && dictionary.rightID(ofWord: $0) == word.right }
        return entries + (same.isEmpty ? words : same).map(Int32.init)
    }

    private func setReading(_ units: [UInt16], after context: String) {
        // Only the last word before the reading matters
        let context = Array(context.utf16.suffix(Lattice.contextLength))
        if context != lattice.context {
            lattice = Lattice(dictionary: dictionary, userDictionary: userDictionary, history: historyIndex, context: context)
        }
        lattice.setReading(units)
    }

    /// Remember that the user chose a text for a reading, so that it comes first next time, and its words sooner in other
    /// readings. `context` is the text before it
    public func learn(_ text: String, for reading: String, after context: String = "") {
        let units = Array(reading.utf16)
        let textUnits = Array(text.utf16)
        guard !units.isEmpty, !textUnits.isEmpty else { return }
        var words: [ConversionHistory.Word] = []
        var phraseWords: [ConversionHistory.Word] = []
        var corrections = Set<ConversionHistory.Word>()
        setReading(units, after: context)
        let expected = Set((lattice.rankedPaths(limit: 1).first?.nodes ?? []).map { [lattice.nodes[$0].start, lattice.nodes[$0].word] })
        let path = lattice.path(beginningWith: textUnits).flatMap { $0.text == textUnits ? $0 : nil }
        if textUnits == units.map(katakana), textUnits != units, path?.nodes.count != 1 {
            // In no dictionary as one word. A noun from now on
            words = [ConversionHistory.Word(reading: reading, text: text, left: 0, right: 0, isNew: true)]
            phraseWords = words
            corrections = Set(words)
        } else if let path {
            var previous: Lattice.Node?
            for index in path.nodes {
                let node = lattice.nodes[index]
                var surface: [UInt16] = []
                lattice.appendText(of: node, to: &surface)
                let isNew = node.word == Lattice.Node.katakana
                let word = ConversionHistory.Word(
                    reading: String(decoding: units[Int(node.start)..<Int(node.end)], as: UTF16.self),
                    text: String(decoding: surface, as: UTF16.self), left: isNew ? 0 : node.left, right: isNew ? 0 : node.right, isNew: isNew)
                words.append(word)
                // Particles and endings would come up where they do not belong
                let startsPhrase = previous.map { dictionary.isPhraseBoundary(right: $0.right, left: node.left) } ?? true
                if startsPhrase, node.word != Lattice.Node.passthrough, node.word != Lattice.Node.number {
                    phraseWords.append(word)
                    if !expected.contains([node.start, node.word]) { corrections.insert(word) }
                }
                previous = node
            }
        }
        var pairs = zip(words, words.dropFirst()).map { ConversionHistory.Pair(previous: $0, word: $1) }
        if let lastWord, let first = words.first, context.hasSuffix(lastWord.text) {
            pairs.append(ConversionHistory.Pair(previous: lastWord, word: first))
        }
        // Nearly anything follows a particle, so a pair with one says little
        pairs.removeAll { Self.isHiragana($0.previous.text) || Self.isHiragana($0.word.text) }
        let isNew = words.contains { $0.isNew && learned.words[$0] == nil }
        beforeLast = (learned.before(words: phraseWords, pairs: pairs, for: reading), lastWord)
        learned.add(words: phraseWords, corrections: corrections, pairs: pairs, text: text, for: reading)
        if isNew {
            update()
        } else {
            historyIndex.add(words: phraseWords, pairs: pairs, of: learned, ids: ids)
            lattice = Lattice(dictionary: dictionary, userDictionary: userDictionary, history: historyIndex)
            correcting = nil
        }
        lastWord = words.last
    }

    /// Forget the last text learned, because the user took it back. Does nothing when called again
    public func unlearn() {
        guard let before = beforeLast else { return }
        beforeLast = nil
        learned.restore(before.history)
        lastWord = before.lastWord
        update()
    }

    /// Tell that the user left a reading as it was typed. If it would come first but for something learned, learn it, so that a
    /// word chosen once (・ for 、) does not stay ahead of it for good. Returns whether it did.
    ///
    /// Otherwise it is not learned: people also leave in hiragana what they would rather have in kanji
    @discardableResult
    public func learnAsTyped(_ reading: String, after context: String = "") -> Bool {
        func isFirst(in converter: Converter) -> Bool {
            converter.candidates(for: reading, after: context, corrects: true).first?.text == reading
        }
        guard !learned.isEmpty, !reading.isEmpty, !isFirst(in: self) else { return false }
        let unlearned = Converter(dictionary: dictionary)
        unlearned.userWords = userWords
        guard isFirst(in: unlearned) else { return false }
        learn(reading, for: reading, after: context)
        return true
    }

    /// Candidates for the whole reading (the user's shortcuts, then the best first), then for its first phrase, then the reading itself.
    /// Symbols for the whole reading come after a few conversions, or right after the reading when it is a symbol too
    /// What was chosen for the same reading before comes first of all but the shortcuts. `context` is the text before the reading.
    /// With `predicts`, also offers words that go on past the reading.
    /// With `corrects`, also offers the best way to write it with marks added that were left out, if that is likelier.
    /// With `now`, also offers the dates of words like きょう
    public func candidates(
        for reading: String, after context: String = "", limit: Int = 10, predicts: Bool = false, corrects: Bool = false, now: CalendarTime? = nil
    ) -> [Candidate] {
        let units = Array(reading.utf16)
        guard !units.isEmpty else { return [] }
        setReading(units, after: context)

        var candidates: [Candidate] = []
        var seen = Set<Candidate>()
        func add(_ text: [UInt16], length: Int, kind: Candidate.Kind = .conversion, reading: [UInt16]? = nil) {
            let candidate = Candidate(
                text: String(decoding: text, as: UTF16.self), reading: String(decoding: reading ?? Array(units[..<length]), as: UTF16.self),
                readingLength: length, kind: kind)
            // The same text is not worth offering twice, whatever its kind
            var key = candidate
            key.kind = .conversion
            key.reading = ""
            if seen.insert(key).inserted { candidates.append(candidate) }
        }

        for text in lattice.userDictionary.shortcuts(for: units) { add(text, length: units.count) }
        // さんじゅっぷ is on its way to 三十分, not wrong for さんじゅっぶ
        let amounts = predicts ? Rewrites.amounts(beginningWith: units) : []
        let correction = corrects && amounts.isEmpty ? self.correction(of: units) : nil
        let ranked = lattice.rankedPaths(limit: limit)
        // ブラうさ開く is not worth offering when ブラウザ開く is that much likelier
        let isMistyped = (correction?.gain ?? 0) > Corrections.certainGain
        let paths = isMistyped ? ranked.filter { $0.nodes.count == 1 } : lattice.withoutUnlikely(ranked)
        // What followed the same word before is a better guess than what was chosen last
        if let best = paths.first, historyIndex.pairBonus(context: lattice.context, word: lattice.nodes[best.nodes[0]].word) > 0 {
            add(best.text, length: units.count)
        }
        // Chosen by mistake, 2重五日 would come first for good
        let numbers = Rewrites.numbersToKeep(in: paths.first?.text ?? [])
        for text in (learned.texts[reading] ?? []).reversed()
        where !userDictionary.suppressesPart(of: Array(text.utf16), for: units) && Rewrites.has(numbers, Array(text.utf16))
            && !Rewrites.hasMixedNumber(Array(text.utf16)) {
            add(Array(text.utf16), length: units.count)
        }
        var symbols = lattice.dictionary.symbols.symbols(for: units)
        if userDictionary.suppressesWords {
            let common = symbols.texts.prefix(symbols.commonCount).filter { !userDictionary.suppresses($0, for: units) }
            let rare = symbols.texts.dropFirst(symbols.commonCount).filter { !userDictionary.suppresses($0, for: units) }
            symbols = (common + rare, common.count)
        }
        let isSymbol = !units.contains { (0x3041...0x309F).contains($0) }
        // Enough to be seen, without pushing the other conversions of words like まる far back. 空 and the like for から come first
        var conversionsBeforeSymbols = min(isSymbol ? 1 : 3, paths.count)
        while !isSymbol, conversionsBeforeSymbols < paths.count, Self.isPlainWriting(paths[conversionsBeforeSymbols].text) {
            conversionsBeforeSymbols += 1
        }
        let earlySymbols = isSymbol ? symbols.texts.count : min(symbols.commonCount, 5)
        // The last phrase is not known either while a correction is likelier
        let isLikelyMistyped = (correction?.gain ?? 0) > Corrections.leadingGain
        let predictions = predicts ? predictions(for: units, best: isLikelyMistyped ? nil : ranked.first, amounts: amounts) : (user: [], dictionary: [])
        if let correction, isLikelyMistyped { add(correction.text, length: units.count, kind: .correction, reading: correction.reading) }
        // Go on the way the text began: 12月25日, not 12月二十五日
        func hasDigits(before text: [UInt16]) -> Bool { (lattice.context.suffix(10) + text).contains(where: Rewrites.isDigit) }
        let spelled = Rewrites.spelledNumber(units[...])
        func addSpelled() {
            guard let spelled else { return }
            let texts = [Rewrites.inKanji(spelled.value), Array(String(spelled.value).utf16)]
            for text in spelled.isCertain || hasDigits(before: []) ? texts.reversed() : texts { add(text, length: units.count, kind: .number) }
        }
        if let spelled, spelled.isCertain { addSpelled() }
        for path in paths.prefix(1) {
            let digits = Rewrites.withDigits(path.text)
            if let digits, Rewrites.prefersDigits(path.text) || hasDigits(before: path.text) { add(digits, length: units.count, kind: .number) }
            add(path.text, length: units.count)
            if let digits { add(digits, length: units.count, kind: .number) }
        }
        let phrase = SpelledPhrase(units[...])
        if let phrase, phrase.cost != nil { add(phrase.kanji, length: units.count, kind: .number) }
        for text in Rewrites.numbers(for: reading) { add(Array(text.utf16), length: units.count, kind: .number) }
        if let correction { add(correction.text, length: units.count, kind: .correction, reading: correction.reading) }
        // Ahead of the other conversions when it is likelier than they are, as when the typed part is no word by itself
        let likely = predictions.dictionary.filter { ranked.count < 2 || $0.cost < ranked[1].cost }
        // One form of the date can be seen without scrolling. More would push out the words
        let dates = now.map { Rewrites.dates(for: reading, now: $0) } ?? []
        for text in dates.prefix(1) { add(Array(text.utf16), length: units.count, kind: .date) }
        for word in predictions.user { add(word.text, length: units.count, kind: .prediction, reading: word.reading) }
        for word in likely { add(word.text, length: units.count, kind: .prediction, reading: word.reading) }
        for path in paths.prefix(min(conversionsBeforeSymbols, 3)) {
            add(path.text, length: units.count)
            if let digits = Rewrites.withDigits(path.text) { add(digits, length: units.count, kind: .number) }
        }
        addSpelled()
        if let phrase { for text in [phrase.digits, phrase.kanji] { add(text, length: units.count, kind: .number) } }
        for text in dates { add(Array(text.utf16), length: units.count, kind: .date) }
        for path in paths.prefix(conversionsBeforeSymbols) { add(path.text, length: units.count) }
        for symbol in symbols.texts.prefix(earlySymbols) { add(symbol, length: units.count, kind: .symbol) }
        for word in predictions.dictionary { add(word.text, length: units.count, kind: .prediction, reading: word.reading) }
        for path in paths.dropFirst(conversionsBeforeSymbols) { add(path.text, length: units.count) }
        // A single word: every way the dictionary writes it
        addWords(length: units.count, add: add)
        for symbol in symbols.texts.dropFirst(earlySymbols) { add(symbol, length: units.count, kind: .symbol) }
        for phrase in isMistyped ? correction.map({ [$0.firstPhrase] }) ?? [] : ranked.prefix(3).map({ firstPhrase(of: $0, in: lattice) }) {
            guard phrase.length < units.count else { continue }
            add(phrase.text, length: phrase.length, kind: isMistyped ? .correction : .conversion, reading: phrase.reading)
            if !isMistyped { addWords(length: phrase.length, add: add) }
        }
        add(units, length: units.count, kind: .reading)
        add(units.map(katakana), length: units.count, kind: .reading)
        return candidates
    }

    /// For experiments: each reading the keys may stand for, with what slip (-1: none), and the cost of the best way to write it
    package func slips(_ keys: String, after context: String) -> [(reading: String, kind: Int, cost: Int32)] {
        let units = Array(keys.utf8)
        let (typed, isWhole) = RomajiKeys.convert(units)
        setReading(typed, after: context)
        var costs = TailCosts(of: lattice)
        var readings: [(reading: [UInt16], kind: Int, cost: Int32)] = KeySlip.candidates(for: units, besides: typed).map { slip in
            return (slip.reading, slip.kind.rawValue, costs.leastCost(of: slip.reading, in: &lattice) + slip.kind.firstCost)
        }
        readings.sort { $0.cost < $1.cost }
        readings = [(typed, isWhole ? -1 : -2, Int32(0))] + readings.prefix(12)
        return readings.map { reading, kind, _ in
            lattice.setReading(reading)
            return (String(decoding: reading, as: UTF16.self), kind, lattice.rankedPaths(limit: 1)[0].cost)
        }
    }

    /// For experiments: the ways to write a reading, with their costs
    package func scored(_ reading: String, after context: String, limit: Int) -> [(text: String, cost: Int32)] {
        setReading(Array(reading.utf16), after: context)
        return lattice.rankedPaths(limit: limit).map { (String(decoding: $0.text, as: UTF16.self), $0.cost) }
    }

    /// The best ways to write what the keys of a romaji keyboard were meant to say, allowing for one slip: a key beside the right one,
    /// left out, typed twice or swapped with the next. Best first. `reading` is what the keys should have written
    package func candidates(forKeys keys: String, after context: String = "", limit: Int = 10) -> [Candidate] {
        let units = Array(keys.utf8)
        let (typed, isWhole) = RomajiKeys.convert(units)
        guard !typed.isEmpty else { return [] }
        setReading(typed, after: context)
        var costs = TailCosts(of: lattice)
        // Those likeliest without the words that go together, which take long to look at
        var readings: [(reading: [UInt16], penalty: Int32, cost: Int32)] = KeySlip.candidates(for: units, besides: typed).map { slip in
            return (slip.reading, slip.kind.cost, costs.leastCost(of: slip.reading, in: &lattice) + slip.kind.firstCost)
        }
        readings.sort { $0.cost < $1.cost }
        readings = [(typed, isWhole ? Int32(0) : KeySlip.leftoverCost, Int32(0))] + readings.prefix(KeySlip.triedReadings)
        var found: [(text: [UInt16], reading: [UInt16], cost: Int32)] = []
        for (reading, penalty, _) in readings {
            lattice.setReading(reading)
            let paths = lattice.withoutUnlikely(lattice.rankedPaths(limit: limit))
            found += paths.map { ($0.text, reading, $0.cost + penalty) }
        }
        found.sort { $0.cost < $1.cost }
        var seen = Set<[UInt16]>()
        return found.filter { seen.insert($0.text).inserted }.prefix(limit).map {
            Candidate(
                text: String(decoding: $0.text, as: UTF16.self), reading: String(decoding: $0.reading, as: UTF16.self),
                readingLength: typed.count, kind: $0.reading == typed ? .conversion : .correction)
        }
    }

    /// The best way to write the reading with marks added to it, if that makes it likelier than as it was typed
    private func correction(of units: [UInt16]) -> (text: [UInt16], reading: [UInt16], gain: Int32, firstPhrase: FirstPhrase)? {
        var correcting = self.correcting.flatMap { $0.context == lattice.context ? $0 : nil }
            ?? Lattice(dictionary: dictionary, userDictionary: userDictionary, history: historyIndex, context: lattice.context, corrects: true)
        // Not kept twice, so that it is changed in place
        self.correcting = nil
        correcting.setReading(units)
        defer { self.correcting = correcting }
        let gain = lattice.leastCost - correcting.leastCost
        // Cheaper only with something corrected, so the first of the paths nearly always has it
        guard gain > 0,
            let path = correcting.rankedPaths(limit: 3).first(where: { $0.nodes.contains { correcting.nodes[$0].isCorrected } })
        else { return nil }
        return (path.text, path.nodes.flatMap { correcting.reading(of: correcting.nodes[$0]) }, gain, firstPhrase(of: path, in: correcting))
    }

    /// How much dearer than what is typed a word that goes on past it may be (measured on the beginnings of sentences)
    private static let farFromTyped: Int32 = 2_000

    private typealias Prediction = (text: [UInt16], reading: [UInt16], cost: Int32)

    /// Words that go on past the reading, or past its last phrase: those of the user, and those of the dictionary
    private func predictions(for units: [UInt16], best: Path?, amounts: [(text: [UInt16], reading: [UInt16])]) -> (user: [Prediction], dictionary: [Prediction]) {
        // Too many words begin with one character to guess which
        guard units.count >= 2 else { return ([], []) }
        let reading = String(decoding: units, as: UTF16.self)
        func predictions(_ words: [(reading: String, text: String)]) -> [Prediction] {
            words.lazy.map { (Array($0.text.utf16), Array($0.reading.utf16), 0) }
                .filter { !self.userDictionary.suppressesPart(of: $0.0, for: $0.1) && !Rewrites.hasMixedNumber($0.0) }.prefix(3).map { $0 }
        }
        var user = predictions(learned.texts(beginningWith: reading).map { ($0.reading, $0.text) })
        user += predictions(historyIndex.words(beginningWith: reading, of: learned).map { ($0.reading, $0.text) })
        user += userWords.filter { $0.kind != .shortcut && $0.kind != .suppressed && $0.reading.utf16.count > units.count && $0.reading.hasPrefix(reading) }
            .prefix(3).map { (Array($0.text.utf16), Array($0.reading.utf16), 0) }
        var seen = Set<[UInt16]>()
        user = Array(user.filter { seen.insert($0.text).inserted }.prefix(3))

        func words(after before: [UInt16], start: Int, right: UInt16, cost: Int32) -> [Prediction] {
            guard units.count - start >= 2 else { return [] }
            return dictionary.words(beginningWith: Array(units[start...]), limit: 5) { left, wordRight in
                lattice.transitionCost(right: right, left: left, position: start) + lattice.endCost(right: wordRight)
            }.compactMap { word in
                let reading = dictionary.reading(ofWord: word.word)
                var surface: [UInt16] = []
                dictionary.appendSurface(ofWord: word.word, reading: reading[...], to: &surface)
                // 一番近い for いちばん and 一応正しい for いちおう are words, but hardly ever the one being typed
                guard cost + word.cost - lattice.leastCost < Self.farFromTyped else { return nil }
                if userDictionary.suppresses(surface, for: reading) || !Rewrites.canPredict(surface, afterNumberIn: before) { return nil }
                let text = before + surface
                // The more is still to be typed, the less sure it is. Without this, predictions push down the words typed in full
                return (text, units[..<start] + reading, cost + word.cost + Int32(300 * (start + reading.count - units.count)))
            }
        }
        var predictions = words(after: [], start: 0, right: 0, cost: 0)
        if predictions.isEmpty, let best {
            // The last phrase
            var before: (text: [UInt16], node: Lattice.Node)?
            var text: [UInt16] = []
            var previous: Lattice.Node?
            for index in best.nodes {
                let node = lattice.nodes[index]
                if let previous, dictionary.isPhraseBoundary(right: previous.right, left: node.left) { before = (text, previous) }
                lattice.appendText(of: node, to: &text)
                previous = node
            }
            if let before {
                predictions = words(
                    after: before.text, start: Int(before.node.end), right: before.node.right, cost: before.node.pathCost)
            }
        }
        predictions = amounts.filter { !userDictionary.suppressesPart(of: $0.text, for: $0.reading) }.map { ($0.text, $0.reading, Int32.min) } + predictions
        // 二十五日 as well as 25日. What the user chose comes first
        user = user.flatMap { word in Rewrites.bothForms(of: word.text).map { ($0, word.reading, word.cost) } }
        predictions = predictions.flatMap { word in
            let texts = Rewrites.bothForms(of: word.text)
            return (Rewrites.prefersDigits(word.text) ? texts.reversed() : texts).map { ($0, word.reading, word.cost) }
        }
        return (user, predictions)
    }

    /// The best way to write the reading, leaving out shortcuts, so that the text begins with `prefix`, or nil if the dictionary has none
    public func bestText(for reading: String, beginningWith prefix: String = "") -> String? {
        setReading(Array(reading.utf16), after: "")
        let path = prefix.isEmpty ? lattice.rankedPaths(limit: 1).first : lattice.path(beginningWith: Array(prefix.utf16))
        return path.map { String(decoding: $0.text, as: UTF16.self) }
    }

    /// The first candidate for the whole reading, cut into phrases (bunsetsu), for converting phrase by phrase.
    ///
    /// Their readings together make up the reading. To change where a phrase ends, take the candidates for the new reading of
    /// that phrase, and the phrases of the rest `after` them
    public func phrases(for reading: String, after context: String = "") -> [Phrase] {
        guard let best = candidates(for: reading, after: context, limit: 1).first else { return [] }
        let text = Array(best.text.utf16)
        let units = Array(reading.utf16)
        // A shortcut or a symbol is not made of words
        guard let path = lattice.path(beginningWith: text), path.text == text else { return [Phrase(text: best.text, reading: reading)] }
        var phrases: [Phrase] = []
        var phraseText: [UInt16] = []
        var start = 0
        func endPhrase(at end: Int) {
            phrases.append(
                Phrase(text: String(decoding: phraseText, as: UTF16.self), reading: String(decoding: units[start..<end], as: UTF16.self)))
            phraseText = []
            start = end
        }
        var previous: Lattice.Node?
        for index in path.nodes {
            let node = lattice.nodes[index]
            if let previous, dictionary.isPhraseBoundary(right: previous.right, left: node.left) { endPhrase(at: Int(node.start)) }
            lattice.appendText(of: node, to: &phraseText)
            previous = node
        }
        endPhrase(at: units.count)
        return phrases
    }

    /// A single kanji, or only hiragana or only katakana
    private static func isPlainWriting(_ text: [UInt16]) -> Bool {
        (text.count == 1 && (0x4E00...0x9FFF).contains(text[0]))
            || text.allSatisfy { (0x3041...0x309F).contains($0) || $0 == 0x30FC }
            || text.allSatisfy { (0x30A0...0x30FF).contains($0) }
    }

    private static func isHiragana(_ text: String) -> Bool { text.utf16.allSatisfy { (0x3041...0x309F).contains($0) } }

    /// `length` counts the characters typed
    private typealias FirstPhrase = (text: [UInt16], reading: [UInt16], length: Int)

    private func firstPhrase(of path: Path, in lattice: Lattice) -> FirstPhrase {
        var text: [UInt16] = []
        var reading: [UInt16] = []
        var previous: Lattice.Node?
        for index in path.nodes {
            let node = lattice.nodes[index]
            if let previous, dictionary.isPhraseBoundary(right: previous.right, left: node.left) { break }
            lattice.appendText(of: node, to: &text)
            reading += lattice.reading(of: node)
            previous = node
        }
        return (text, reading, previous.map { Int($0.end) } ?? 0)
    }

    private func addWords(length: Int, add: ([UInt16], Int, Candidate.Kind, [UInt16]?) -> Void) {
        let words = lattice.nodes(endingAt: length).map { lattice.nodes[$0] }
            .filter { $0.start == 0 && $0.word != Lattice.Node.passthrough }
            .sorted { $0.pathCost < $1.pathCost }
        for word in words {
            var text: [UInt16] = []
            lattice.appendText(of: word, to: &text)
            add(text, length, .conversion, nil)
        }
    }
}
