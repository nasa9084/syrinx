import SyrinxDictionaryCompiler
import Foundation
import Testing

@testable import Syrinx

/// A small made-up dictionary: 1 is a noun, 2 a particle, 3 a verb
private func makeDictionary(
    pairs: [(key: UInt32, weight: Int8)] = [], nouns: [(reading: String, surface: String, cost: Int)] = [], statistics: Data = Data()
) throws -> ConversionDictionary {
    let count = 4
    var connection = [Int16](repeating: 1000, count: count * count)
    connection[1 * count + 2] = 0  // noun → particle
    connection[2 * count + 3] = 0  // particle → verb
    var builder = DictionaryBuilder(posCount: count, connection: connection)
    func add(_ reading: String, _ surface: String, _ pos: UInt16, _ cost: Int) {
        builder.words.append(.init(reading: reading, surface: surface, left: pos, right: pos, cost: cost))
    }
    add("はし", "橋", 1, 100)
    add("はし", "箸", 1, 200)
    add("はし", "端", 1, 300)
    add("は", "歯", 1, 500)
    add("は", "は", 2, 0)
    add("を", "を", 2, 0)
    add("がっこう", "学校", 1, 100)
    add("わたる", "渡る", 3, 100)
    add("わたる", "ワタル", 1, 150)
    add("にち", "日", 1, 100)
    for noun in nouns { add(noun.reading, noun.surface, 1, noun.cost) }
    builder.fallbackPOS = (1, 1, 1)
    builder.userForms = [
        UserForm(kind: .noun, ending: 0, pos: 1, suffix: []),
        UserForm(kind: .godanVerb, ending: 0x308B, pos: 3, suffix: Array("る".utf16)),
        UserForm(kind: .godanVerb, ending: 0x308B, pos: 3, suffix: Array("ら".utf16)),
    ]
    builder.symbols = [("、", "、", false), ("、", "，", false), ("はし", "◇", false), ("!", "‼", false), ("を", "𛂜", true)]
    builder.startPenalties[2] = 3000
    builder.wordPairs = pairs
    builder.statistics = statistics
    builder.isPhraseBoundary = { right, left in right == 2 && left != 2 }

    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try builder.build().write(to: url)
    // The mapping stays valid after the file is unlinked
    defer { try? FileManager.default.removeItem(at: url) }
    return try ConversionDictionary(contentsOf: url)
}

struct ConverterTests {
    let dictionary: ConversionDictionary

    init() throws { dictionary = try makeDictionary() }

    @Test func convertsAPhrase() {
        #expect(Converter(dictionary: dictionary).candidates(for: "はしをわたる").first?.text == "橋を渡る")
    }

    /// The features of a text that another one does not have
    private func features(of text: String, not other: String, after context: String = "") -> [(key: UInt32, weight: Int8)] {
        func keys(_ text: String) -> Set<UInt32> {
            var keys = Set<UInt32>()
            WordPairs.forEachFeature(of: Array(text.utf16), after: Array(context.utf16)) { keys.insert($0) }
            return keys
        }
        return keys(text).subtracting(keys(other)).map { ($0, 20) }
    }

    @Test func prefersWordsThatGoTogether() throws {
        let converter = Converter(dictionary: try makeDictionary(pairs: features(of: "端を渡る", not: "橋を渡る")))
        #expect(converter.candidates(for: "はしをわたる").first?.text == "端を渡る")
        #expect(converter.bestText(for: "はしをわたる") == "端を渡る")
    }

    @Test func prefersWordsThatGoWithTheTextBefore() throws {
        let alone = Set(features(of: "箸", not: "橋").map(\.key))
        let pairs = features(of: "箸", not: "橋", after: "皿と").filter { !alone.contains($0.key) }
        let converter = Converter(dictionary: try makeDictionary(pairs: pairs))
        #expect(converter.candidates(for: "はし", after: "皿と").first?.text == "箸")
        #expect(converter.candidates(for: "はし").first?.text == "橋")
    }

    @Test func prefersWordsWrittenBefore() throws {
        let converter = Converter(dictionary: try makeDictionary(pairs: [(0, 1)]))
        #expect(converter.candidates(for: "はしをわたる", after: "川の端。").first?.text == "端を渡る")
        #expect(converter.candidates(for: "はしをわたる", after: "川の端。" + String(repeating: "あ", count: 100)).first?.text == "端を渡る")
        #expect(converter.candidates(for: "はしをわたる", after: "川の岸。").first?.text == "橋を渡る")
    }

    @Test func goesOnFromTheTextBefore() {
        let converter = Converter(dictionary: dictionary)
        #expect(converter.candidates(for: "は").first?.text == "歯")
        #expect(converter.candidates(for: "は", after: "3").first?.text == "は")
        #expect(converter.candidates(for: "は", after: "3。").first?.text == "歯")
    }

    @Test func findsWhatATextEndsWith() {
        func endings(_ text: String) -> [UInt16] { dictionary.endings(of: Array(text.utf16)).map(\.right) }
        #expect(endings("橋を") == [2])
        #expect(endings("橋") == [1])
        #expect(endings("橋を。") == [])
        #expect(endings("") == [])
    }

    /// What Training/statistics.cc would write for these
    private func statistics(grams: [(text: String, likelihood: Float)], pairs: [(one: String, other: String)]) -> Data {
        var file = Data()
        func append(_ value: some FixedWidthInteger) { withUnsafeBytes(of: value.littleEndian) { file.append(contentsOf: $0) } }
        func append(_ values: [Float]) { for value in values { append(value.bitPattern) } }
        /// A binary fuse filter with room enough for each key to have a slot of its own
        func append(_ entries: [(key: UInt64, value: UInt32)], valueBits: UInt64) {
            let (segment, markBits): (UInt64, UInt64) = (1 << 12, 12)
            var slots = [UInt32](repeating: 0, count: Int(3 * segment))
            for (key, value) in entries {
                let hash = Statistics.mix(key &+ 1)
                let first = Int(hash.multipliedFullWidth(by: segment).high)
                #expect(slots[first] == 0)
                slots[first] = (UInt32(truncatingIfNeeded: hash >> 20) & (1 << markBits - 1)) << valueBits | value
            }
            var bytes = [UInt8](repeating: 0, count: slots.count * Int(markBits + valueBits) / 8 + 8)
            for (index, slot) in slots.enumerated() {
                for bit in 0..<Int(markBits + valueBits) where slot >> bit & 1 == 1 {
                    let position = index * Int(markBits + valueBits) + bit
                    bytes[position / 8] |= 1 << (position % 8)
                }
            }
            for value in [1, segment, 1, markBits, valueBits, UInt64(bytes.count)] { append(value) }
            file.append(contentsOf: bytes)
        }
        append(UInt32(0x5354_4154))
        append(UInt32(1))
        append(grams.enumerated().map { index, gram in
            (gram.text.utf16.reversed().reduce(UInt64(0)) { Statistics.mix($0 &* 31 &+ UInt64($1) &+ 1) }, UInt32(index))
        }, valueBits: 8)
        append(grams.map(\.likelihood) + [Float](repeating: 0, count: 256 - grams.count))
        append([Float](repeating: 0, count: 256))
        func hash(_ word: String) -> UInt64 {
            Statistics.mix(word.utf16.reduce(1_469_598_103_934_665_603) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 })
        }
        append(pairs.map { pair in
            let (one, other) = (hash(pair.one), hash(pair.other))
            return (Statistics.mix(min(one, other) &* 31 &+ max(one, other)), 1)
        }, valueBits: 4)
        append([0, 5] + [Float](repeating: 0, count: 14))
        return file
    }

    @Test func choosesWhatIsSeenOften() throws {
        let statistics = statistics(grams: [("端", -1), ("橋", -3), ("箸", -3), ("端を", -0.5)], pairs: [])
        let converter = Converter(dictionary: try makeDictionary(statistics: statistics))
        #expect(converter.candidates(for: "はしをわたる").first?.text == "端を渡る")
    }

    @Test func choosesWhatGoesWithWordsNearIt() throws {
        let converter = Converter(dictionary: try makeDictionary(statistics: statistics(grams: [], pairs: [("料理", "箸"), ("0本", "箸")])))
        #expect(converter.candidates(for: "はしを").first?.text == "橋を")
        #expect(converter.candidates(for: "はしを", after: "料理ができたから、").first?.text == "箸を")
        #expect(converter.candidates(for: "はしを", after: "あと2本、").first?.text == "箸を")
        #expect(converter.candidates(for: "はしを", after: "あの本の").first?.text == "橋を")
    }

    @Test func takesWordsOfTheUserThatAreInNoStatistics() throws {
        let grams: [(String, Float)] = [("橋", -1), ("を", -1), ("渡", -2), ("る", -1)]
        let converter = Converter(dictionary: try makeDictionary(statistics: statistics(grams: grams, pairs: [])))
        #expect(converter.candidates(for: "はしをわたる").first?.text == "橋を渡る")
        converter.userWords = [UserWord(reading: "はし", text: "葉詩")]
        // Not thousands of times less likely than the others
        #expect(converter.candidates(for: "はしをわたる").contains { $0.text == "葉詩を渡る" })
    }

    @Test func refusesBrokenStatistics() throws {
        var broken = statistics(grams: [("橋", -1)], pairs: [])
        broken.removeLast(100)
        #expect(throws: (any Error).self) { try makeDictionary(statistics: broken) }
    }

    @Test func choosesSeveralWordsOfALongReading() throws {
        // The cheapest paths do not have all three of them changed
        let weights = features(of: "箸を渡る", not: "橋を渡る").filter { weight in !features(of: "箸", not: "橋").contains { $0.key == weight.key } }
        let converter = Converter(dictionary: try makeDictionary(pairs: weights.sorted { $0.key < $1.key }))
        #expect(converter.candidates(for: "はしをわたるはしをわたるはしをわたる").first?.text == "箸を渡る箸を渡る箸を渡る")
    }

    @Test func takesNumbersForTheSame() {
        func changed(_ text: String) -> String { String(decoding: WordPairs.withoutNumbers(Array(text.utf16)), as: UTF16.self) }
        #expect(changed("2.5と1,000と12:30") == "0と0と0")
        #expect(changed("三十分で二本、30分で2本") == "0分で0本、0分で0本")
        #expect(changed("一番の一部、唯一、二重") == "一番の一部、唯一、二重")
    }

    // MARK: - Keys

    @Test func readsTheKeysOfARomajiKeyboard() {
        func kana(_ keys: String) -> String { String(decoding: RomajiKeys.convert(Array(keys.utf8)).kana, as: UTF16.self) }
        #expect(kana("gakkouniittekimasu") == "がっこうにいってきます")
        #expect(kana("konnnichiha,annaihonya.") == "こんにちは、あんあいほにゃ。")
        #expect(kana("matcha-thi-xtu") == "まっちゃーてぃーっ")
        #expect(RomajiKeys.convert(Array("hashwo".utf8)).isWhole == false)
    }

    @Test(arguments: [
        ("hashiwowataru", "橋を渡る", Candidate.Kind.conversion), ("hasihwowataru", "橋を渡る", .correction), ("hashiwowatatu", "橋を渡る", .correction),
        ("hashiwowaaru", "橋を渡る", .correction), ("hashhiwowataru", "橋を渡る", .correction),
    ])
    func correctsOneSlip(keys: String, text: String, kind: Candidate.Kind) {
        let best = Converter(dictionary: dictionary).candidates(forKeys: keys).first
        #expect(best?.text == text)
        #expect(best?.kind == kind)
    }

    @Test func knowsTheCostOfAnotherReadingWithoutConvertingIt() {
        func lattice(_ reading: String) -> Lattice {
            var lattice = Lattice(dictionary: dictionary, context: [])
            lattice.setReading(Array(reading.utf16))
            return lattice
        }
        let typed = lattice("はしをわたるがっこうは")
        var costs = TailCosts(of: typed)
        var other = typed
        for reading in ["はしをわたるがっこは", "はをわたるがっこうは", "ははしをわたるがっこうは", "はしをわたるがっこうを"] {
            #expect(costs.leastCost(of: Array(reading.utf16), in: &other) == lattice(reading).paths(limit: 1)[0].cost)
        }
    }

    @Test func readsTheWordPairsItWrote() throws {
        let read = try WordPairFile.read(WordPairFile.write([(0xFFFF_FFFF, -127), (7, 3)]))
        #expect(read.map(\.key) == [7, 0xFFFF_FFFF])
        #expect(read.map(\.weight) == [3, -127])
        #expect(throws: WordPairFile.ReadError.self) { try WordPairFile.read(Data(count: 4)) }
    }

    @Test func offersOtherWaysToWriteAWordInOrder() {
        let texts = Converter(dictionary: dictionary).candidates(for: "はし").map(\.text)
        #expect(Array(texts.prefix(3)) == ["橋", "箸", "端"])
        #expect(texts.suffix(2) == ["はし", "ハシ"])
        #expect(Set(texts).count == texts.count)
    }

    @Test func leavesOutWhatHardlyAnyoneMeans() throws {
        let converter = Converter(dictionary: try makeDictionary(nouns: [
            ("はし", "嘴", 3000), ("を", "緒", 900), ("はしおき", "箸置き", 200), ("はしくれ", "端くれ", 5000),
        ]))
        func texts(_ reading: String, corrects: Bool = false) -> [String] {
            converter.candidates(for: reading, corrects: corrects).filter { $0.readingLength == reading.utf16.count }.map(\.text)
        }
        // A rare word is offered by itself, but not as a part of a longer text
        #expect(texts("はし").contains("嘴"))
        #expect(converter.candidates(for: "はしをわたる").contains { $0.text == "箸を渡る" })
        #expect(!texts("はしを").contains("嘴を"))
        // A particle is not written as another word, unless it is typed alone
        #expect(texts("を").contains("緒"))
        #expect(texts("はしを").contains("端を"))
        #expect(!texts("はしを").contains { $0.contains("緒") })
        // Nothing is made of a mistyped reading but the reading itself
        #expect(texts("かつこうを", corrects: true) == ["学校を", "かつこうを", "カツコウヲ"])
        // A word that goes on past the reading, but not a rare one
        let predictions = converter.candidates(for: "はし", predicts: true).filter { $0.kind == .prediction }.map(\.text)
        #expect(predictions == ["箸置き"])
        // What was chosen is offered all the same
        converter.learn("橋緒", for: "はしを")
        #expect(texts("はしを").contains("橋緒"))
    }

    @Test func offersTheFirstPhraseWithItsLength() {
        let candidates = Converter(dictionary: dictionary).candidates(for: "はしをわたる")
        #expect(candidates.contains(Candidate(text: "橋を", reading: "はしを", readingLength: 3, kind: .conversion)))
    }

    @Test func cutsTheFirstCandidateIntoPhrases() {
        let converter = Converter(dictionary: dictionary)
        #expect(converter.phrases(for: "はしをわたる") == [Phrase(text: "橋を", reading: "はしを"), Phrase(text: "渡る", reading: "わたる")])
        // The one chosen before, not the cheapest
        converter.learn("端を渡る", for: "はしをわたる")
        #expect(converter.phrases(for: "はしをわたる").map(\.text) == ["端を", "渡る"])
        // Not made of words
        converter.userWords = [UserWord(reading: "はしを", text: "橋を渡ります。", kind: .shortcut)]
        #expect(converter.phrases(for: "はしを") == [Phrase(text: "橋を渡ります。", reading: "はしを")])
        #expect(converter.phrases(for: "") == [])
    }

    @Test func offersWhatWasChosenForTheReadingFirst() {
        let converter = Converter(dictionary: dictionary)
        converter.learn("端", for: "はし")
        converter.learn("箸", for: "はし")
        #expect(converter.candidates(for: "はし").prefix(3).map(\.text) == ["箸", "端", "橋"])
        converter.history = ConversionHistory()
        #expect(converter.candidates(for: "はし").first?.text == "橋")
    }

    @Test func usesLearnedWordsInOtherReadings() {
        let converter = Converter(dictionary: dictionary)
        converter.learn("箸", for: "はし")
        #expect(converter.candidates(for: "はしをわたる").first?.text == "箸を渡る")
    }

    @Test func forgetsWhatWasTakenBack() {
        let converter = Converter(dictionary: dictionary)
        converter.learn("端", for: "はし")
        let before = converter.history
        converter.learn("箸", for: "はし", after: "端")
        #expect(converter.candidates(for: "はし").first?.text == "箸")
        converter.unlearn()
        #expect(converter.history == before)
        #expect(converter.candidates(for: "はし").first?.text == "端")
        // Only the last one
        converter.unlearn()
        #expect(converter.history == before)
    }

    @Test func putsBackWhatLearningPushedDown() {
        let converter = Converter(dictionary: dictionary)
        #expect(!converter.learnAsTyped("、"))
        converter.learn("，", for: "、")
        #expect(converter.candidates(for: "、").first?.text == "，")
        #expect(converter.learnAsTyped("、"))
        #expect(converter.candidates(for: "、").first?.text == "、")
        #expect(!converter.learnAsTyped("、"))
        // Would not come first without learning either
        converter.learn("箸", for: "はし")
        #expect(!converter.learnAsTyped("はし"))
        #expect(converter.candidates(for: "はし").first?.text == "箸")
    }

    @Test func learnsWhichWordFollowsAnother() {
        let converter = Converter(dictionary: dictionary)
        converter.learn("ワタル", for: "わたる")
        converter.learn("箸", for: "はし", after: "ワタル")
        converter.learn("端", for: "はし")
        #expect(converter.candidates(for: "はし", after: "ワタル").first?.text == "箸")
        #expect(converter.candidates(for: "はし").first?.text == "端")
        #expect(converter.candidates(for: "わたるはし").first?.text == "ワタル箸")
    }

    @Test func learnsAReadingInKatakanaAsAWord() {
        let converter = Converter(dictionary: dictionary)
        converter.learn("カナリア", for: "かなりあ")
        #expect(converter.candidates(for: "かなりあをわたる").first?.text == "カナリアを渡る")
    }

    @Test func keepsTheHistoryWhenSaved() throws {
        let converter = Converter(dictionary: dictionary)
        converter.learn("箸", for: "はし")
        converter.learn("カナリア", for: "かなりあ")
        let saved = try JSONEncoder().encode(converter.history)
        let other = Converter(dictionary: dictionary)
        other.history = try JSONDecoder().decode(ConversionHistory.self, from: saved)
        #expect(other.history == converter.history)
        for reading in ["はし", "はしをわたる", "かなりあを"] {
            #expect(other.candidates(for: reading) == converter.candidates(for: reading))
        }
    }

    @Test func forgetsTheOldestPastTheLimit() {
        var history = ConversionHistory()
        for number in 0...5_000 {
            let word = ConversionHistory.Word(reading: "\(number)", text: "\(number)", left: 1, right: 1)
            history.add(words: [word], corrections: [], pairs: [], text: word.text, for: word.reading)
        }
        #expect(history.words.count == 4_500)
        #expect(history.texts.count == 4_500)
        #expect(history.texts["0"] == nil && history.texts["5000"] == ["5000"])
    }

    @Test func predictsWordsThatGoOnPastTheReading() {
        let converter = Converter(dictionary: dictionary)
        converter.userWords = [
            UserWord(reading: "わたりどり", text: "渡り鳥"), UserWord(reading: "わたしのじゅうしょ", text: "東京都", kind: .shortcut),
        ]
        func predictions(_ reading: String, predicts: Bool = true) -> [Candidate] {
            converter.candidates(for: reading, predicts: predicts).filter { $0.kind == .prediction }
        }
        #expect(predictions("わた").map(\.text) == ["渡り鳥", "渡る", "ワタル"])
        #expect(predictions("わた").map(\.reading) == ["わたりどり", "わたる", "わたる"])
        #expect(predictions("わた").allSatisfy { $0.readingLength == 2 })
        #expect(predictions("はしをわた").first == Candidate(text: "橋を渡る", reading: "はしをわたる", readingLength: 5, kind: .prediction))
        #expect(predictions("わた", predicts: false).isEmpty)
        #expect(predictions("わ").isEmpty)
    }

    @Test func predictsASentenceOnlyFromHalfOfIt() throws {
        let converter = Converter(dictionary: dictionary)
        func predicts(_ reading: String, _ converter: Converter) -> Bool {
            converter.candidates(for: reading, predicts: true).contains { $0.text == "橋をわたる橋" }
        }
        converter.learn("橋をわたる橋", for: "はしをわたるはし")
        #expect(!predicts("はしを", converter))
        #expect(predicts("はしをわ", converter))
        // Typed again, so it may be typed once more
        converter.learn("橋をわたる橋", for: "はしをわたるはし")
        #expect(predicts("はしを", converter))
        let restored = Converter(dictionary: dictionary)
        restored.history = try JSONDecoder().decode(ConversionHistory.self, from: JSONEncoder().encode(converter.history))
        #expect(predicts("はしを", restored))
    }

    @Test func predictsWhatWasChosenBefore() {
        let converter = Converter(dictionary: dictionary)
        converter.learn("箸を渡る", for: "はしをわたる")
        #expect(converter.candidates(for: "はしを", predicts: true).contains { $0.kind == .prediction && $0.text == "箸を渡る" })
    }

    @Test func keepsTheBeginningTheCallerChose() {
        let converter = Converter(dictionary: dictionary)
        #expect(converter.bestText(for: "はしをわたる", beginningWith: "箸") == "箸を渡る")
        #expect(converter.bestText(for: "はしをわたる", beginningWith: "端をワ") == "端をワタル")
        #expect(converter.bestText(for: "はしをわたる") == "橋を渡る")
        #expect(converter.bestText(for: "はしをわたる", beginningWith: "川") == nil)
        #expect(converter.bestText(for: "はし", beginningWith: "橋を") == nil)
    }

    @Test func typingAndDeletingGiveTheSameAsStartingOver() {
        let converter = Converter(dictionary: dictionary)
        for reading in ["は", "はし", "はしを", "はしをわ", "はしを", "はしをわたる", "はしわたる", "わたる", "", "はし"] {
            #expect(converter.candidates(for: reading) == Converter(dictionary: dictionary).candidates(for: reading))
        }
    }

    @Test func putsBackMarksThatWereLeftOut() {
        let converter = Converter(dictionary: dictionary)
        #expect(!converter.candidates(for: "かつこう").contains { $0.text == "学校" })
        #expect(
            converter.candidates(for: "かつこう", corrects: true).first
                == Candidate(text: "学校", reading: "がっこう", readingLength: 4, kind: .correction))
        #expect(converter.candidates(for: "かっこうをわたる", corrects: true).first?.text == "学校を渡る")
        // One mark for another
        #expect(converter.candidates(for: "がづこう", corrects: true).first?.text == "学校")
        // ご is never taken for こ
        #expect(!converter.candidates(for: "がつごう", corrects: true).contains { $0.text == "学校" })
        // As typed, when that is as likely
        #expect(converter.candidates(for: "はしをわたる", corrects: true) == converter.candidates(for: "はしをわたる"))
        // Typing on and going back gives the same as starting over
        for reading in ["か", "かつ", "かつこう", "かつこ", "かつこう"] {
            #expect(
                converter.candidates(for: reading, corrects: true)
                    == Converter(dictionary: dictionary).candidates(for: reading, corrects: true))
        }
        converter.learn("学校", for: "がっこう")
        #expect(converter.candidates(for: "かつこう", corrects: true).first?.text == "学校")
        converter.userWords = [UserWord(reading: "がっこう", text: "学校", kind: .suppressed)]
        converter.history = ConversionHistory()
        #expect(!converter.candidates(for: "かつこう", corrects: true).contains { $0.text == "学校" })
    }

    @Test func passesOtherCharactersThrough() {
        let converter = Converter(dictionary: dictionary)
        #expect(converter.candidates(for: "はしは12km").first?.text == "橋は12km")
        #expect(converter.candidates(for: "😀").first?.text == "😀")
        #expect(converter.candidates(for: "ぬ").first?.text == "ぬ")
        #expect(converter.candidates(for: "").isEmpty)
    }

    @Test func usesTheUsersNounsInSentences() {
        let converter = Converter(dictionary: dictionary)
        #expect(converter.candidates(for: "かなりあをわたる").first?.text != "Kanariaを渡る")
        converter.userWords = [
            UserWord(reading: "かなりあ", text: "Kanaria"), UserWord(reading: "かなりあ", text: "金糸雀"),
            UserWord(reading: "", text: "空"),
        ]
        #expect(converter.candidates(for: "かなりあをわたる").first?.text == "Kanariaを渡る")
        #expect(converter.bestText(for: "かなりあをわたる", beginningWith: "金") == "金糸雀を渡る")
        #expect(converter.candidates(for: "かなりあを").contains(Candidate(text: "金糸雀を", reading: "かなりあを", readingLength: 5, kind: .conversion)))
        converter.userWords = []
        #expect(converter.candidates(for: "かなりあをわたる").first?.text != "Kanariaを渡る")
    }

    @Test func inflectsTheUsersVerbs() {
        let converter = Converter(dictionary: dictionary)
        converter.userWords = [UserWord(reading: "ぐぐる", text: "ググる", kind: .godanVerb)]
        #expect(converter.candidates(for: "はしをぐぐる").first?.text == "橋をググる")
        #expect(converter.candidates(for: "はしをぐぐら").first?.text == "橋をググら")
        #expect(converter.candidates(for: "ぐぐ").first?.text == "ぐぐ")
        // Written in a way that cannot inflect: a noun
        converter.userWords = [UserWord(reading: "ぐぐる", text: "検索", kind: .godanVerb)]
        #expect(converter.candidates(for: "ぐぐるを").first?.text == "検索を")
        #expect(converter.candidates(for: "ぐぐら").first?.text != "検索ら")
    }

    @Test func offersTheDatesOfWords() {
        let now = CalendarTime(year: 2026, month: 12, day: 31, hour: 17, minute: 5)
        func dates(_ reading: String) -> [String] {
            Converter(dictionary: dictionary).candidates(for: reading, now: now).filter { $0.kind == .date }.map(\.text)
        }
        #expect(dates("きょう") == ["12月31日", "12/31", "12月31日(木)", "2026年12月31日", "2026/12/31", "令和8年12月31日"])
        #expect(dates("あした").contains("2027年1月1日"))
        #expect(dates("げつようび").first == "1月4日")
        #expect(dates("もくよう").first == "12月31日")
        #expect(dates("らいげつ") == ["1月", "2027年1月"])
        #expect(dates("ことし") == ["2026年", "令和8年"])
        #expect(dates("いま") == ["17:05", "17時5分", "午後5時5分"])
        #expect(Converter(dictionary: dictionary).candidates(for: "きょう").allSatisfy { $0.kind != .date })
    }

    @Test func countsDays() {
        var day = CalendarTime(year: 2023, month: 12, day: 31)
        #expect(day.weekday == 6)
        var seen: [String] = []
        for _ in 0..<800 {
            let next = day.adding(days: 1)
            #expect(next.adding(days: -1) == day)
            #expect(next.weekday == (day.weekday + 1) % 7)
            if next.day == 1 { seen.append("\(day.month)/\(day.day)") }
            day = next
        }
        #expect(day == CalendarTime(year: 2026, month: 3, day: 10))
        #expect(seen.prefix(4) == ["12/31", "1/31", "2/29", "3/31"])
        #expect(seen.contains("2/28"))
    }

    @Test func rewritesDigitsAndYears() {
        #expect(Rewrites.numbers(for: "1225") == ["12/25", "12月25日", "12:25", "12時25分", "1,225"])
        #expect(Rewrites.numbers(for: "10000") == ["10,000", "1万"])
        #expect(Rewrites.numbers(for: "123456789") == ["123,456,789", "1億2345万6789"])
        #expect(Rewrites.numbers(for: "0930") == ["9/30", "9月30日", "9:30", "9時30分"])
        #expect(Rewrites.numbers(for: "09012345678").isEmpty)
        #expect(Rewrites.numbers(for: "25").isEmpty)
        #expect(Rewrites.numbers(for: "2026ねん") == ["令和8年"])
        #expect(Rewrites.numbers(for: "1989ねん") == ["平成元年", "昭和64年"])
        #expect(Rewrites.numbers(for: "れいわ8ねん") == ["2026年"])
        #expect(Rewrites.numbers(for: "へいせいがんねん") == ["1989年"])
    }

    @Test func readsNumbersInWords() {
        func number(_ reading: String) -> Int? { Rewrites.spelledNumber(Array(reading.utf16)[...])?.value }
        #expect(number("にじゅうご") == 25)
        #expect(number("せんきゅうひゃく") == 1900)
        #expect(number("さんびゃくろくじゅうご") == 365)
        #expect(number("いちまんごせん") == 15000)
        #expect(number("じゅうまん") == 100_000)
        #expect(number("ご") == nil)
        #expect(number("じゅう") == nil)
        #expect(number("じゅうひゃく") == nil)
        #expect(number("にじゅうごにち") == nil)
        for value in 11..<30_000 where value % 7 == 0 {
            #expect(Rewrites.withDigits(Rewrites.inKanji(value) + "円".utf16).map { String(decoding: $0, as: UTF16.self) }
                == (value % 10_000 == 0 || value > 10_000 ? "\(value / 10_000)万\(value % 10_000 == 0 ? "" : String(value % 10_000))円" : "\(value)円"))
        }
        #expect(Converter(dictionary: dictionary).candidates(for: "にじゅうご").prefix(2).map(\.text) == ["25", "二十五"])
        // 午前 is no 5000
        #expect(number("ごぜん") == nil)
        #expect(number("さんぜんごひゃく") == 3500)
        #expect(number("ろっぴゃくじゅう") == 610)
    }

    @Test func readsNumbersWithWhatTheyCount() {
        func phrase(_ reading: String) -> [String]? {
            SpelledPhrase(Array(reading.utf16)[...]).map { [$0.digits, $0.kanji].map { String(decoding: $0, as: UTF16.self) } }
        }
        #expect(phrase("くじさんじゅっぷん") == ["9時30分", "九時三十分"])
        #expect(phrase("じゅうじはん") == ["10時半", "十時半"])
        #expect(phrase("ごぜんくじ") == ["午前9時", "午前九時"])
        #expect(phrase("ごごじゅうにじごふん") == ["午後12時5分", "午後十二時五分"])
        #expect(phrase("にさんにち") == ["2、3日", "二、三日"])
        #expect(phrase("ごろくにん") == ["5、6人", "五、六人"])
        #expect(phrase("れいてんご") == ["0.5", "〇・五"])
        #expect(phrase("じゅうにてんさんよん") == ["12.34", "十二・三四"])
        #expect(phrase("さんぶんのいち") == ["3分の1", "三分の一"])
        for reading in ["にさん", "しごと", "じゅう", "にじゅうごじ", "てんご", "ぶんのいち", "いちじゅうさん"] { #expect(phrase(reading) == nil) }
        // Other words too, so they are only offered, and not used in sentences
        for reading in ["くじ", "じゅっぷん"] { #expect(SpelledPhrase(Array(reading.utf16)[...])?.cost == nil) }
        // 3点後 or 3.5, as the words around it say
        #expect(SpelledPhrase(Array("さんてんご".utf16)[...])!.cost! > SpelledPhrase.certainCost)
        #expect(phrase("さんまるに") == ["302", "三〇二"])
        #expect(phrase("ぜろさんいちにさんよん") == ["031234", "〇三一二三四"])

        let converter = Converter(dictionary: dictionary)
        #expect(converter.candidates(for: "くじさんじゅっぷん").prefix(2).map(\.text) == ["9時30分", "九時三十分"])
        #expect(converter.candidates(for: "はしをにさんにち").first?.text == "橋を2、3日")
        #expect(converter.candidates(for: "くじ").contains { $0.text == "9時" && $0.kind == .number })
    }

    @Test func predictsAmountsInDigitsAndKanji() {
        func amounts(_ reading: String) -> [String] {
            Rewrites.amounts(beginningWith: Array(reading.utf16)).map { String(decoding: $0.text, as: UTF16.self) }
        }
        #expect(amounts("にじゅうごに") == ["二十五日", "二十五人"])
        #expect(amounts("さんじゅっぷ") == ["三十分"])
        for reading in ["にじゅうごにち", "にじゅうご", "はしに"] { #expect(amounts(reading).isEmpty) }
        func forms(_ text: String) -> [String] { Rewrites.bothForms(of: Array(text.utf16)).map { String(decoding: $0, as: UTF16.self) } }
        #expect(forms("25日") == ["25日", "二十五日"])
        #expect(forms("二十五時間") == ["二十五時間", "25時間"])
        for text in ["25日に橋を渡る", "2026年", "05分", "一人", "橋"] { #expect(forms(text) == [text]) }

        let converter = Converter(dictionary: dictionary)
        func predictions() -> [String] {
            converter.candidates(for: "にじゅうごに", predicts: true, corrects: true).filter { $0.kind == .prediction }.map(\.text)
        }
        #expect(predictions().prefix(4) == ["25日", "二十五日", "25人", "二十五人"])
        // What was chosen comes first, and brings the other form with it
        converter.learn("二十五日", for: "にじゅうごにち")
        #expect(predictions().prefix(2) == ["二十五日", "25日"])
    }

    @Test func leavesOutNumbersCutWrong() {
        func isMixed(_ text: String) -> Bool { Rewrites.hasMixedNumber(Array(text.utf16)) }
        for text in ["2十五日", "二十5日", "1二月", "2重五日", "二重5日", "二十五日2", "十二十分"] { #expect(isMixed(text)) }
        for text in ["2千円", "5万", "二重三重", "二重", "二十五日", "12月二十五日", "12月2", "二三十人", "五十歩百歩"] { #expect(!isMixed(text)) }
        func numbers(_ text: String) -> [[String]] {
            Rewrites.numbersToKeep(in: Array(text.utf16)).map { $0.map { String(decoding: $0, as: UTF16.self) } }
        }
        #expect(numbers("十二月二十五日") == [["十二", "12"], ["二十五", "25"]])
        #expect(numbers("二千円") == [["二千", "2000", "2千"]])
        for text in ["五十嵐", "十五", "一人"] { #expect(numbers(text).isEmpty) }
        // Digits go on as digits
        let converter = Converter(dictionary: dictionary)
        #expect(converter.candidates(for: "にじゅうご", after: "12月").first?.text == "25")
        #expect(converter.candidates(for: "はしをにじゅうご").first?.text == "橋を二十五")
        func canPredict(_ word: String) -> Bool { Rewrites.canPredict(Array(word.utf16), afterNumberIn: Array("二十五".utf16)) }
        #expect(["日", "日間", "日目"].allSatisfy(canPredict))
        #expect(!["日常", "日程度", "似"].contains(where: canPredict))
        #expect(Rewrites.canPredict(Array("前".utf16), afterNumberIn: Array("3日".utf16)))
        #expect(!Rewrites.canPredict(Array("前髪".utf16), afterNumberIn: Array("3日".utf16)))
        // Learned by mistake
        converter.learn("二重5日", for: "にじゅうごにち")
        converter.learn("端", for: "はし")
        #expect(converter.candidates(for: "にじゅうごにち").allSatisfy { $0.text != "二重5日" })
        #expect(converter.candidates(for: "はし").first?.text == "端")
    }

    @Test func writesNumbersInTextWithDigits() {
        func digits(_ text: String) -> String? { Rewrites.withDigits(Array(text.utf16)).map { String(decoding: $0, as: UTF16.self) } }
        #expect(digits("会議は二十五日の十五時です") == "会議は25日の15時です")
        #expect(digits("一万五千円") == "1万5000円")
        #expect(digits("百円") == "100円")
        #expect(digits("四時に") == "4時に")
        #expect(digits("十%") == "10%")
        #expect(digits("卵を十個買って十キロ走った") == "卵を10個買って10キロ走った")
        #expect(digits("三階の二百五号室") == "3階の205号室")
        for text in ["五十嵐", "八百屋", "数十人", "一人", "十分", "二三日", "第三十回", "今日", "一時", "千曲川", "百人一首"] { #expect(digits(text) == nil) }
        func prefersDigits(_ text: String) -> Bool { Rewrites.prefersDigits(Array(text.utf16)) }
        for text in ["二十五日", "二十万円", "六十キロ"] { #expect(prefersDigits(text)) }
        for text in ["百円", "五十音", "四十九日", "二十四の瞳"] { #expect(!prefersDigits(text)) }
    }

    @Test func offersSymbols() {
        let converter = Converter(dictionary: dictionary)
        #expect(converter.candidates(for: "、").map(\.text) == ["、", "，"])
        #expect(converter.candidates(for: "！").map(\.text) == ["！", "‼"])
        #expect(converter.candidates(for: "はし").prefix(4).map(\.text) == ["橋", "箸", "端", "◇"])
        #expect(converter.candidates(for: "を").map(\.text) == ["を", "𛂜", "ヲ"])
        #expect(!converter.candidates(for: "はしを").contains { $0.text.contains("◇") })
        #expect(converter.candidates(for: "は").allSatisfy { $0.kind != .symbol })
    }

    @Test func offersShortcutsOnlyForTheWholeReading() {
        let converter = Converter(dictionary: dictionary)
        converter.userWords = [UserWord(reading: "はし", text: "東京都千代田区", kind: .shortcut)]
        #expect(converter.candidates(for: "はし").prefix(2).map(\.text) == ["東京都千代田区", "橋"])
        #expect(!converter.candidates(for: "はしをわたる").contains { $0.text.contains("東京") })
    }

    @Test func writesUnknownForeignWordsInKatakana() {
        let converter = Converter(dictionary: dictionary)
        #expect(converter.candidates(for: "ふぁはしあを").first?.text == "ファハシアを")
        // Nothing foreign about it
        #expect(!converter.candidates(for: "ぬめりを").contains { $0.text == "ヌメリを" })
        #expect(!converter.candidates(for: "さむーい").prefix(1).contains { $0.text == "サムーイ" })
    }

    @Test func learnsAnUnknownForeignWordInsideAReading() {
        let converter = Converter(dictionary: dictionary)
        converter.learn("ファハシアを渡る", for: "ふぁはしあをわたる")
        #expect(converter.candidates(for: "ふぁはしあ").first?.text == "ファハシア")
        #expect(converter.candidates(for: "ふぁはしあは").first?.text == "ファハシアは")
    }

    @Test func takesAllNumbersForTheSameInWordPairs() throws {
        let weights = features(of: "箸を", not: "橋を", after: "2")
        let converter = Converter(dictionary: try makeDictionary(pairs: weights.sorted { $0.key < $1.key }))
        #expect(converter.candidates(for: "はしを", after: "38").first?.text == "箸を")
    }

    @Test func leavesOutSuppressedWords() {
        let converter = Converter(dictionary: dictionary)
        converter.learn("橋", for: "はし")
        converter.learn("橋を渡る", for: "はしをわたる")
        converter.userWords = [
            UserWord(reading: "はし", text: "橋", kind: .suppressed), UserWord(reading: "はし", text: "◇", kind: .suppressed),
            UserWord(reading: "わたる", text: "渡る", kind: .suppressed), UserWord(reading: "わたる", text: "ワタル", kind: .suppressed),
            UserWord(reading: "を", text: "を", kind: .suppressed),
        ]
        func texts(_ reading: String) -> [String] { converter.candidates(for: reading, predicts: true).map(\.text) }
        #expect(texts("はし").first == "箸")
        #expect(!texts("はし").contains { $0.contains("橋") || $0 == "◇" })
        #expect(!texts("はしをわたる").contains { $0.contains("橋") || $0.contains("渡") })
        #expect(texts("はしを").first == "箸を")
        #expect(!texts("はしをわた").contains { $0.contains("橋") || $0.contains("渡") })
        #expect(!texts("わた").contains("渡る"))
        // What was typed stays
        #expect(texts("わたる").contains("わたる") && texts("わたる").contains("ワタル"))
        converter.userWords = []
        #expect(texts("はし").first == "橋")
    }

    @Test func typingAndDeletingWithUserWordsGiveTheSameAsStartingOver() {
        func make() -> Converter {
            let converter = Converter(dictionary: dictionary)
            converter.userWords = [UserWord(reading: "はしを", text: "ハシヲ"), UserWord(reading: "しをわ", text: "シヲワ")]
            return converter
        }
        let converter = make()
        for reading in ["は", "はし", "はしを", "はしをわ", "はしを", "はしをわたる", "はしわたる", "しをわ", "", "はしを"] {
            #expect(converter.candidates(for: reading) == make().candidates(for: reading))
        }
    }

    @Test func rejectsFilesThatAreNotDictionaries() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("not a dictionary".utf8).write(to: url)
        #expect(throws: ConversionDictionary.LoadError.self) { try ConversionDictionary(contentsOf: url) }
    }
}

struct TrieTests {
    /// Every reading is found with its own words, and nothing else is
    @Test func findsExactlyTheReadingsPutIn() throws {
        var generator = SystemRandomNumberGenerator()
        let kana = Array("あいうえおかきくけこーが")
        var readings: Set<String> = []
        while readings.count < 2000 {
            readings.insert(String((0..<Int.random(in: 1...6, using: &generator)).map { _ in kana.randomElement(using: &generator)! }))
        }
        var builder = DictionaryBuilder(posCount: 1, connection: [0])
        builder.words = readings.map { .init(reading: $0, surface: "<\($0)>", left: 0, right: 0, cost: 0) }
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try builder.build().write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let dictionary = try ConversionDictionary(contentsOf: url)

        func surfaces(of reading: String) -> [String] {
            var node = ConversionDictionary.root
            for unit in reading.utf16 {
                guard let child = dictionary.child(of: node, code: KanaCode.encode(unit)) else { return [] }
                node = child
            }
            guard let words = dictionary.words(at: node) else { return [] }
            return (words.start..<words.end).map { word in
                var text: [UInt16] = []
                dictionary.appendSurface(ofWord: word, reading: [], to: &text)
                return String(decoding: text, as: UTF16.self)
            }
        }
        for reading in readings { #expect(surfaces(of: reading) == ["<\(reading)>"]) }
        for prefix in readings.prefix(300).map({ $0.prefix(2) }) {
            let found = dictionary.words(beginningWith: Array(prefix.utf16), limit: 5_000) { _, _ in 0 }
                .map { String(decoding: dictionary.reading(ofWord: $0.word), as: UTF16.self) }
            #expect(found.count == Set(found).count)
            #expect(Set(found) == readings.filter { $0.hasPrefix(prefix) && $0.count > prefix.count })
        }
        for _ in 0..<2000 {
            let reading = String((0..<4).map { _ in kana.randomElement(using: &generator)! })
            #expect(surfaces(of: reading).isEmpty == !readings.contains(reading))
        }
    }
}
