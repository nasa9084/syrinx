/// Numbers spelled out together with what they count, where the words by themselves are taken for others: くじさんじゅっぷん
/// (9時30分), ごろくにん (5、6人), れいてんご (0.5) and
/// さんぶんのいち (3分の1)
struct SpelledPhrase {
    var digits: [UInt16]
    var kanji: [UInt16]
    /// What it costs as a word in a sentence, or nil when it is another word as often, like くじ and さんてんご
    var cost: Int32?

    /// Low enough to win over the words that make up the same reading
    static let certainCost: Int32 = 3_000
    /// 第二次反抗期 is no 第2時半
    private static let halfCost: Int32 = 6_500
    /// Enough to win over 夜時, but not over よじ登る
    private static let fourCost: Int32 = 4_500

    /// ごてんに is 5.2 in an earthquake of 5.2, but 5点に when five of something go somewhere
    private static let decimalCost: Int32 = 6_500

    private init(_ digits: String, _ kanji: String, cost: Int32? = certainCost) {
        self.digits = Array(digits.utf16)
        self.kanji = Array(kanji.utf16)
        self.cost = cost
    }

    init?(_ reading: ArraySlice<UInt16>) {
        guard let phrase = Self.pairs[Array(reading)] ?? Self.time(reading) ?? Self.decimal(reading) ?? Self.fraction(reading) ?? Self.code(reading) else { return nil }
        self = phrase
    }

    /// Whether a phrase can end with this character
    static func canEnd(with unit: UInt16) -> Bool { endings.contains(unit) }
    static func canBegin(with unit: UInt16) -> Bool { beginnings.contains(unit) }
    private static let beginnings = Set("いにさよしごろなはきくせひじれぜ".utf16)
    private static let endings = Set(pairs.keys.compactMap(\.last) + "じんいちにごろくなはうぜる".utf16)

    private static func kanji(_ number: Int) -> String { number == 0 ? "〇" : String(decoding: Rewrites.inKanji(number), as: UTF16.self) }

    // MARK: - Times

    private static let clock = UInt16(0x3058)  // じ
    private static let half = Array("はん".utf16)
    private static let four = Array("よ".utf16)
    private static let halvesOfDay = [("ごぜん", "午前"), ("ごご", "午後")].map { (reading: Array($0.0.utf16), text: $0.1) }

    private static let hours: [[UInt16]: Int] = {
        let ones = [["れい"], ["いち"], ["に"], ["さん"], ["よ"], ["ご"], ["ろく"], ["しち", "なな"], ["はち"], ["く"]]
        var hours: [[UInt16]: Int] = [:]
        for hour in 0...24 {
            let tens = ["", "じゅう", "にじゅう"][hour / 10]
            for one in hour % 10 == 0 && hour > 0 ? [""] : ones[hour % 10] { hours[Array((tens + one).utf16)] = hour }
        }
        return hours
    }()

    private static let minutes: [[UInt16]: Int] = {
        let ones = [
            ["じゅっぷん", "じっぷん"], ["いっぷん"], ["にふん"], ["さんぷん"], ["よんぷん"], ["ごふん"], ["ろっぷん"], ["ななふん"], ["はっぷん", "はちふん"],
            ["きゅうふん"],
        ]
        let digits = ["", "", "に", "さん", "よん", "ご"]
        var minutes: [[UInt16]: Int] = [:]
        for minute in 1...59 {
            let (ten, one) = (minute / 10, minute % 10)
            let tens = ten == 0 ? "" : one == 0 ? digits[ten] : digits[ten] + "じゅう"
            for one in ones[one] { minutes[Array((tens + one).utf16)] = minute }
        }
        return minutes
    }()

    private static func time(_ reading: ArraySlice<UInt16>) -> SpelledPhrase? {
        // じゅっぷん is in the dictionary as 十分 only
        if let minute = minutes[Array(reading)] { return SpelledPhrase("\(minute)分", "\(kanji(minute))分", cost: nil) }
        let halfOfDay = halvesOfDay.first { reading.starts(with: $0.reading) && reading.count > $0.reading.count + 1 }
        let rest = reading.dropFirst(halfOfDay?.reading.count ?? 0)
        // The じ of じゅう is no hour
        for end in rest.indices where rest[end] == clock && end > rest.startIndex {
            guard let hour = hours[Array(rest[..<end])] else { continue }
            let after = rest[(end + 1)...]
            let day = halfOfDay?.text ?? ""
            let (digits, text) = ("\(day)\(hour)時", "\(day)\(kanji(hour))時")
            if after.isEmpty {
                // Unlike 3時, 4時 is not in the dictionary
                return SpelledPhrase(digits, text, cost: halfOfDay != nil ? certainCost : rest[..<end].elementsEqual(four) ? fourCost : nil)
            }
            if after.elementsEqual(half) { return SpelledPhrase(digits + "半", text + "半", cost: halfOfDay != nil ? certainCost : halfCost) }
            if let minute = minutes[Array(after)] { return SpelledPhrase(digits + "\(minute)分", text + "\(kanji(minute))分") }
        }
        return nil
    }

    // MARK: - One number or the next

    private static let pairs: [[UInt16]: SpelledPhrase] = {
        let numbers = [
            ("いちに", 1), ("にさん", 2), ("さんし", 3), ("さんよん", 3), ("さんよ", 3), ("しご", 4), ("ごろく", 5), ("ごろっ", 5), ("ろくしち", 6),
            ("ろくなな", 6), ("しちはち", 7), ("しちはっ", 7), ("ななはち", 7),
        ]
        let counters = [
            ("にち", "日"), ("にん", "人"), ("ねん", "年"), ("かい", "回"), ("こ", "個"), ("ふん", "分"), ("ぷん", "分"), ("じかん", "時間"), ("ど", "度"),
            ("まい", "枚"), ("ほん", "本"), ("ぼん", "本"), ("ぽん", "本"), ("さつ", "冊"), ("しゅうかん", "週間"), ("かげつ", "か月"), ("ひき", "匹"),
            ("びき", "匹"), ("ぴき", "匹"), ("びょう", "秒"),
        ]
        var pairs: [[UInt16]: SpelledPhrase] = [:]
        for (number, first) in numbers {
            for (counter, text) in counters {
                pairs[Array((number + counter).utf16)] = SpelledPhrase(
                    "\(first)、\(first + 1)\(text)", "\(kanji(first))、\(kanji(first + 1))\(text)")
            }
        }
        return pairs
    }()

    // MARK: - Decimals and fractions

    private static let point = Array("てん".utf16)
    private static let part = Array("ぶんの".utf16)
    private static let digitReadings = [
        ("れい", 0), ("ぜろ", 0), ("いち", 1), ("いっ", 1), ("に", 2), ("さん", 3), ("よん", 4), ("ご", 5), ("ろく", 6), ("なな", 7), ("はち", 8),
        ("はっ", 8), ("きゅう", 9),
    ].map { (reading: Array($0.0.utf16), value: $0.1) }

    private static func number(_ reading: ArraySlice<UInt16>) -> Int? {
        digitReadings.first { reading.elementsEqual($0.reading) }?.value ?? Rewrites.spelledNumber(reading)?.value
    }

    private static func fraction(_ reading: ArraySlice<UInt16>) -> SpelledPhrase? {
        guard reading.count > part.count,
            let start = reading.indices.dropLast(part.count).first(where: { reading[$0...].starts(with: part) }),
            let below = number(reading[..<start]), let above = number(reading[(start + part.count)...]), below > 1, above > 0
        else { return nil }
        // さんぶんのに can go on with a particle
        return SpelledPhrase("\(below)分の\(above)", "\(kanji(below))分の\(kanji(above))", cost: above == 2 ? nil : certainCost)
    }

    private static func decimal(_ reading: ArraySlice<UInt16>) -> SpelledPhrase? {
        guard reading.count >= 4, let start = reading.indices.dropLast(2).first(where: { reading[$0...].starts(with: point) }) else { return nil }
        let whole = reading[..<start]
        guard let value = number(whole) else { return nil }
        var fraction = ""
        var rest = reading[(start + point.count)...]
        while let digit = digitReadings.first(where: { rest.starts(with: $0.reading) }) {
            fraction += String(digit.value)
            rest = rest.dropFirst(digit.reading.count)
        }
        guard rest.isEmpty, !fraction.isEmpty else { return nil }
        // さんてんに is 3点に
        return SpelledPhrase(
            "\(value).\(fraction)", "\(kanji(value))・\(fraction.map { kanji($0.wholeNumberValue ?? 0) }.joined())",
            cost: fraction.count >= 2 || value == 0 || value > 10 ? certainCost : decimalCost)
    }

    // MARK: - Numbers read digit by digit

    private static let zeros = ["まる", "ぜろ", "れい"].map { Array($0.utf16) }

    /// さんまるに (302), as in the number of a room, and the numbers of telephones
    private static func code(_ reading: ArraySlice<UInt16>) -> SpelledPhrase? {
        guard reading.count >= 4 else { return nil }
        var digits: [Int] = []
        var rest = reading
        while !rest.isEmpty {
            if let zero = zeros.first(where: { rest.starts(with: $0) }) {
                digits.append(0)
                rest = rest.dropFirst(zero.count)
            } else if let digit = digitReadings.first(where: { rest.starts(with: $0.reading) }) {
                digits.append(digit.value)
                rest = rest.dropFirst(digit.reading.count)
            } else {
                return nil
            }
        }
        if digits.count == 2, digits[0] == 0, reading.starts(with: zeros[1]), digits[1] != 2 {
            return SpelledPhrase(digits.map(String.init).joined(), digits.map(kanji).joined(), cost: decimalCost)
        }
        guard (3...8).contains(digits.count) else { return nil }
        let isRoom = digits.count <= 4 && digits[0] != 0 && digits.dropFirst().dropLast().contains(0)
        guard isRoom || digits[0] == 0 || digits.count >= 4 else { return nil }
        return SpelledPhrase(digits.map(String.init).joined(), digits.map(kanji).joined(), cost: isRoom || digits[0] == 0 ? certainCost : decimalCost)
    }
}
