/// Other ways to write numbers and dates, which no dictionary can hold
enum Rewrites {
    // MARK: - Dates

    private static let days: [String: Int] = [
        "きょう": 0, "ほんじつ": 0, "あした": 1, "あす": 1, "みょうにち": 1, "あさって": 2, "みょうごにち": 2, "しあさって": 3,
        "きのう": -1, "さくじつ": -1, "おととい": -2, "おとつい": -2, "いっさくじつ": -2, "さきおととい": -3,
    ]
    private static let weekdays = ["げつよう", "かよう", "すいよう", "もくよう", "きんよう", "どよう", "にちよう"]
    private static let weekdayNames = ["月", "火", "水", "木", "金", "土", "日"]
    private static let months = ["こんげつ": 0, "らいげつ": 1, "さらいげつ": 2, "せんげつ": -1, "せんせんげつ": -2]
    private static let years = ["ことし": 0, "らいねん": 1, "さらいねん": 2, "きょねん": -1, "さくねん": -1, "おととし": -2]

    /// The date or time that a word stands for now: 12月25日 for きょう
    static func dates(for reading: String, now: CalendarTime) -> [String] {
        if let days = days[reading] { return dates(of: now.adding(days: days)) }
        if let weekday = weekdays.firstIndex(where: { reading == $0 || reading == $0 + "び" }) {
            // The next one, or today
            return dates(of: now.adding(days: (weekday - now.weekday + 7) % 7))
        }
        if let months = months[reading] {
            let month = now.adding(months: months)
            return ["\(month.month)月", "\(month.year)年\(month.month)月"]
        }
        if let years = years[reading] { return ["\(now.year + years)年"] + Era.years(of: now.year + years) }
        switch reading {
        case "いま", "じこく": return times(of: now)
        case "にちじ": return ["\(now.year)/\(now.month)/\(now.day) \(now.hour):\(twoDigits(now.minute))"]
        default: return []
        }
    }

    private static func dates(of day: CalendarTime) -> [String] {
        let short = "\(day.month)月\(day.day)日"
        return [short, "\(day.month)/\(day.day)", "\(short)(\(weekdayNames[day.weekday]))", "\(day.year)年\(short)", "\(day.year)/\(day.month)/\(day.day)"]
            + Era.years(of: day.year).prefix(1).map { $0 + short }
    }

    private static func times(of time: CalendarTime) -> [String] {
        let hour = time.hour % 12
        return [
            "\(time.hour):\(twoDigits(time.minute))", "\(time.hour)時\(time.minute)分", "\(time.hour < 12 ? "午前" : "午後")\(hour)時\(time.minute)分",
        ]
    }

    private static func twoDigits(_ number: Int) -> String { number < 10 ? "0\(number)" : String(number) }

    // MARK: - Numbers

    /// Other ways to write a reading that is a number in digits, or a year: 1,225 and 12/25 for 1225, 令和8年 for 2026ねん
    static func numbers(for reading: String) -> [String] {
        if reading.hasSuffix("ねん") { return years(for: String(reading.dropLast(2))) }
        let digits = Array(reading.utf8)
        guard digits.count >= 3, digits.count <= 16, digits.allSatisfy({ (0x30...0x39).contains($0) }), let number = Int(reading) else { return [] }
        var texts: [String] = []
        if digits.count <= 4 {
            let first = number / 100
            let second = number % 100
            if (1...12).contains(first), second >= 1, second <= CalendarTime.daysInMonth(first) { texts += ["\(first)/\(second)", "\(first)月\(second)日"] }
            if first < 24, second < 60 { texts += ["\(first):\(twoDigits(second))", "\(first)時\(second == 0 ? "" : "\(second)分")"] }
        }
        // Not an amount, but a code or a telephone number
        guard digits[0] != 0x30 else { return texts }
        if digits.count >= 4 { texts.append(separated(digits)) }
        if number >= 10_000 { texts.append(withLargeUnits(number)) }
        return texts
    }

    private static func years(for reading: String) -> [String] {
        if reading.utf8.count == 4, let year = Int(reading) { return Era.years(of: year) }
        for era in Era.allCases where reading.hasPrefix(era.reading) {
            let count = reading.dropFirst(era.reading.count)
            guard let count = count == "がん" ? 1 : Int(count), count >= 1, era.firstYear + count - 1 <= era.lastYear else { return [] }
            return ["\(era.firstYear + count - 1)年"]
        }
        return []
    }

    private static func separated(_ digits: [UInt8]) -> String {
        var text: [UInt8] = []
        for (index, digit) in digits.enumerated() {
            if index > 0, (digits.count - index) % 3 == 0 { text.append(0x2C) }
            text.append(digit)
        }
        return String(decoding: text, as: UTF8.self)
    }

    /// 1万5000 for 15000
    private static func withLargeUnits(_ number: Int) -> String {
        var rest = number
        var parts: [String] = []
        for unit in ["", "万", "億", "兆"] {
            if rest % 10_000 > 0 { parts.append("\(rest % 10_000)\(unit)") }
            rest /= 10_000
        }
        return parts.reversed().joined()
    }

    // MARK: - Numbers in words

    private static let digitReadings: [(reading: [UInt16], value: Int)] = [
        ("いち", 1), ("いっ", 1), ("に", 2), ("さん", 3), ("よん", 4), ("しち", 7), ("し", 4), ("ご", 5), ("ろく", 6), ("ろっ", 6), ("なな", 7),
        ("はち", 8), ("はっ", 8), ("きゅう", 9), ("く", 9),
    ].map { (Array($0.0.utf16), $0.1) }
    private static let unitReadings: [(reading: [UInt16], value: Int)] = [
        ("せん", 1000), ("ぜん", 1000), ("ひゃく", 100), ("びゃく", 100), ("ぴゃく", 100), ("じゅう", 10),
    ].map { (Array($0.0.utf16), $0.1) }
    private static let tenThousand = Array("まん".utf16)

    /// The number a whole reading spells out with units: 25 for にじゅうご.
    /// It is certain when it has three words or more. にじゅう (二重), せんに (先に) and さんじゅうし (三銃士) are other words too
    static func spelledNumber(_ reading: ArraySlice<UInt16>) -> (value: Int, isCertain: Bool)? {
        var rest = reading
        var wordCount = 0
        func take(_ words: [(reading: [UInt16], value: Int)], after digit: Int? = nil) -> Int? {
            guard let word = words.first(where: { rest.starts(with: $0.reading) }) else { return nil }
            // さんぜん, but not ごぜん (午前)
            switch rest.first {
            case 0x305C, 0x3073: guard digit == 3 else { return nil }  // ぜ, び
            case 0x3074: guard digit == 6 || digit == 8 else { return nil }  // ぴ
            default: break
            }
            rest = rest.dropFirst(word.reading.count)
            wordCount += 1
            return word.value
        }
        /// Up to 9999. The units come from the largest to the smallest, each once
        func part() -> Int {
            var value = 0
            var least = 10_000
            while true {
                let before = (rest, wordCount)
                let digit = take(digitReadings)
                if let unit = take(unitReadings, after: digit), unit < least {
                    value += (digit ?? 1) * unit
                    least = unit
                } else {
                    (rest, wordCount) = before
                    return value + (least > 1 ? take(digitReadings) ?? 0 : 0)
                }
            }
        }
        var value = part()
        if value > 0, rest.starts(with: tenThousand) {
            rest = rest.dropFirst(tenThousand.count)
            wordCount += 1
            value = value * 10_000 + part()
        }
        return rest.isEmpty && wordCount >= 2 ? (value, wordCount >= 3 && reading.last != 0x3057) : nil
    }

    /// What is counted most, by the reading. The commoner first
    private static let counterReadings: [(reading: [UInt16], text: [UInt16])] = [
        ("にち", "日"), ("にん", "人"), ("ねん", "年"), ("えん", "円"), ("ふん", "分"), ("ぷん", "分"), ("じかん", "時間"), ("びょう", "秒"),
        ("かい", "回"), ("かげつ", "か月"), ("さい", "歳"), ("めい", "名"), ("まい", "枚"), ("ばん", "番"), ("けん", "件"), ("だい", "台"),
        ("しゅうかん", "週間"), ("てん", "点"), ("ぱーせんと", "パーセント"),
    ].map { (Array($0.0.utf16), Array($0.1.utf16)) }

    /// The amounts that a reading ending within the counter can become: 二十五日 and 二十五人 for にじゅうごに. The likeliest first
    static func amounts(beginningWith reading: [UInt16]) -> [(text: [UInt16], reading: [UInt16])] {
        for end in reading.indices.dropFirst().reversed() {
            let typed = reading[end...]
            // さんじゅっ. With a counter after it, it is nothing else
            let isShortened = reading[..<end].suffix(3) == Array("じゅっ".utf16)[...]
            let numberReading = isShortened ? reading[..<(end - 1)] + Array("う".utf16) : reading[..<end]
            guard let number = spelledNumber(numberReading), number.isCertain || isShortened else { continue }
            return counterReadings.filter { $0.reading.count > typed.count && $0.reading.starts(with: typed) }.prefix(2)
                .map { (inKanji(number.value) + $0.text, reading[..<end] + $0.reading) }
        }
        return []
    }

    /// An amount as it is, and in the other form: 25日 and 二十五日. Longer texts only as they are, so that they do not take up twice the room
    static func bothForms(of text: [UInt16]) -> [[UInt16]] {
        let unit = text.drop(while: isNumber)
        guard unit.count < text.count, unit.count <= 2 || unit.allSatisfy({ (0x30A1...0x30FC).contains($0) }) else { return [text] }
        return [text] + [withDigits(text) ?? withKanji(text)].compactMap { $0 }
    }

    /// The text with the amounts in it in kanji: 二十五日 for 25日. nil when it has none
    static func withKanji(_ text: [UInt16]) -> [UInt16]? {
        var result: [UInt16] = []
        var isChanged = false
        var index = 0
        while index < text.count {
            let digits = text[index...].prefix(while: isDigit)
            guard !digits.isEmpty else {
                result.append(text[index])
                index += 1
                continue
            }
            // Not years, 1.5時間 or 1,000円
            if (2...3).contains(digits.count), digits.first != 0x30, digits.endIndex < text.count, isCounter(text[digits.endIndex]),
                index == 0 || !Array(".,/:-、".utf16).contains(text[index - 1]), let number = Int(String(decoding: digits, as: UTF16.self)) {
                result += inKanji(number)
                isChanged = true
            } else {
                result += digits
            }
            index = digits.endIndex
        }
        return isChanged ? result : nil
    }

    private static let kanjiDigits = Array("〇一二三四五六七八九".utf16)
    private static let kanjiUnits: [UInt16: Int] = Dictionary(uniqueKeysWithValues: zip("十百千".utf16, [10, 100, 1000]))
    private static let largeUnits = Array("万億兆".utf16)
    /// What a number can count. Not the 嵐 of 五十嵐 or the 屋 of 八百屋
    private static let counters = UnitSet("年月日時分秒人円回個歳才度番本枚冊台階件名点号週泊杯匹頭歩羽曲行位通社校代種問周便軒畳章着".utf16)

    static func inKanji(_ number: Int) -> [UInt16] {
        guard number < 10_000 else { return inKanji(number / 10_000) + Array("万".utf16) + (number % 10_000 > 0 ? inKanji(number % 10_000) : []) }
        var text: [UInt16] = []
        for (unit, value) in zip("千百十".utf16, [1000, 100, 10]) where number / value % 10 > 0 {
            if number / value % 10 > 1 { text.append(kanjiDigits[number / value % 10]) }
            text.append(unit)
        }
        return number % 10 > 0 ? text + [kanjiDigits[number % 10]] : text
    }

    /// The text with its numbers in digits: 25日 for 二十五日. nil when it has none. 一人 or 十分 are words as often as numbers, so they do not count
    static func withDigits(_ text: [UInt16]) -> [UInt16]? {
        var result: [UInt16] = []
        var index = 0
        var isChanged = false
        while index < text.count {
            let start = index
            while index < text.count, kanjiDigits.contains(text[index]) || kanjiUnits[text[index]] != nil { index += 1 }
            guard index > start else {
                result.append(text[index])
                index += 1
                continue
            }
            let number = text[start..<index]
            let before = start > 0 ? text[start - 1] : nil
            let after = index < text.count ? text[index] : nil
            if let value = value(of: number), canStandBefore(number, before), canFollow(after),
                number.count > 1 || after.map(largeUnits.contains) ?? false || before.map(largeUnits.contains) ?? false
                    || isAmount(number[start], before: text[index...]) {
                result += Array(String(value).utf16)
                isChanged = true
            } else {
                result += number
            }
        }
        return isChanged ? result : nil
    }

    /// Whether a text has a number that people mostly write in digits: 25日 and 60キロ rather than 二十五日 and 六十キロ
    static func prefersDigits(_ text: [UInt16]) -> Bool {
        guard !namesWithNumbers.contains(where: text.contains) else { return false }
        return text.indices.contains { index in
            index >= 2 && isKanjiNumber(text[index - 1]) && isKanjiNumber(text[index - 2])
                && (isCounter(text[index]) || largeUnits.contains(text[index]) || isKatakana(text[index]))
        }
    }

    private static let namesWithNumbers = ["四十九日", "二百十日", "五十歩百歩"].map { Array($0.utf16) }

    /// Whether one character is a number that can be written in digits too: 100円 and 4時, but not 十分, 一時 or 千曲川
    private static func isAmount(_ number: UInt16, before rest: ArraySlice<UInt16>) -> Bool {
        guard let counter = rest.first else { return false }
        let after = rest.dropFirst().first
        let isTenOrHundred = number == kanjiTen || number == kanjiHundred
        // 十個買う, 百円玉, and 十キロ
        if isTenOrHundred, plainCounters.contains(counter) || isKatakana(counter) { return true }
        guard after.map({ !(0x4E00...0x9FFF).contains($0) || aroundCounters.contains($0) || $0 == half }) ?? true else { return false }
        if kanjiUnits[number] != nil { return isCounter(counter) && counter != minute || counter == 0xFF05 || counter == 0x25 }
        return (counter == hour || plainCounters.contains(counter)) && number != kanjiDigits[1]
    }

    private static let (kanjiTen, kanjiHundred) = (UInt16(0x5341), UInt16(0x767E))
    /// Those that are not in other words with a number before them
    private static let plainCounters = UnitSet("個枚冊台円回匹杯歳階".utf16)
    private static func isKatakana(_ unit: UInt16) -> Bool { (0x30A1...0x30FA).contains(unit) }

    private static let (hour, minute, half) = (UInt16(0x6642), UInt16(0x5206), UInt16(0x534A))
    /// What follows a counter: 三日前, 三日後, 三日間, 三日目
    private static let aroundCounters = Array("間目前後".utf16)

    private static func canStandBefore(_ number: ArraySlice<UInt16>, _ before: UInt16?) -> Bool {
        // 数十人, 何百, and 2千
        guard let before else { return true }
        return !Array("数何幾第".utf16).contains(before) && !(0x30...0x39).contains(before)
    }

    private static func canFollow(_ after: UInt16?) -> Bool {
        guard let after else { return true }
        return counters.contains(after) || largeUnits.contains(after) || !(0x4E00...0x9FFF).contains(after)
    }

    // MARK: - Numbers cut wrong

    /// 重
    private static let layer: UInt16 = 0x91CD

    /// Whether digits and kanji are mixed in one number, as in 2十五 and 二十5, or 重 stands for 十, as in 二重5日.
    /// 2千, 5万 and 二重三重 are fine
    static func hasMixedNumber(_ text: [UInt16]) -> Bool {
        // に after 25日 is a particle. 12月2 goes on to 12月25日
        if text.count >= 3, isDigit(text[text.count - 1]), isNumber(text[text.count - 3]), isCounter(text[text.count - 2]),
            !Array("年月時".utf16).contains(text[text.count - 2]) {
            return true
        }
        return text.indices.dropFirst().contains { index in
            let (first, second) = (text[index - 1], text[index])
            if isDigit(first) && second != 0x5343 && isKanjiNumber(second) || isKanjiNumber(first) && isDigit(second) { return true }
            // 十二十
            if index >= 2, let larger = kanjiUnits[text[index - 2]], kanjiDigits.contains(first), let unit = kanjiUnits[second], unit >= larger { return true }
            return first == layer && index >= 2 && isNumber(text[index - 2]) && isNumber(second)
                && !(index + 1 < text.count && text[index + 1] == layer)
        }
    }

    /// The numbers in a text that is likely right, which the other ways to write the same reading should have too: 二十五 of
    /// 二十五日, not 二重5日. Each in all its forms. Without a counter, only those too long to be another word
    static func numbersToKeep(in text: [UInt16]) -> [[[UInt16]]] {
        text.indices.filter { isKanjiNumber(text[$0]) && ($0 == 0 || !isKanjiNumber(text[$0 - 1])) }.compactMap { start in
            let number = text[start...].prefix(while: isKanjiNumber)
            let hasCounter = number.endIndex < text.count && (counters.contains(text[number.endIndex]) || largeUnits.contains(text[number.endIndex]))
            // 二重三重
            if number.endIndex < text.count, text[number.endIndex] == layer { return nil }
            guard number.count >= (hasCounter ? 2 : 3), let value = value(of: number) else { return nil }
            return [Array(number), Array(String(value).utf16)] + (value % 1000 == 0 ? [Array("\(value / 1000)千".utf16)] : [])
        }
    }

    /// Whether a text has all of `numbers`, in one form or another
    static func has(_ numbers: [[[UInt16]]], _ text: [UInt16]) -> Bool { numbers.allSatisfy { $0.contains { text.contains($0) } } }

    static func isCounter(_ unit: UInt16) -> Bool { counters.contains(unit) }

    /// Whether a word can be predicted right after a number: 日, 日間 and 日目 after 二十五, but not 日常.
    /// Nor 前髪 after 二十五日
    static func canPredict(_ word: [UInt16], afterNumberIn before: [UInt16]) -> Bool {
        guard let last = before.last, let first = word.first else { return true }
        if isCounter(last), before.dropLast().last.map(isNumber) ?? false, aroundCounters.contains(first) { return word.count == 1 }
        return !isNumber(last) || isCounter(first) && word.dropFirst().allSatisfy(aroundCounters.contains) && word.count <= 2
    }

    private static func isNumber(_ unit: UInt16) -> Bool { isDigit(unit) || isKanjiNumber(unit) }

    static func isDigit(_ unit: UInt16) -> Bool { (0x30...0x39).contains(unit) }

    private static func isKanjiNumber(_ unit: UInt16) -> Bool { kanjiDigits.contains(unit) || kanjiUnits[unit] != nil }

    /// 25 for 二十五. nil for 二三 and the like
    private static func value(of number: ArraySlice<UInt16>) -> Int? {
        var value = 0
        var digit: Int?
        var least = 10_000
        for character in number {
            if let unit = kanjiUnits[character] {
                guard unit < least, digit != 0 else { return nil }
                value += (digit ?? 1) * unit
                digit = nil
                least = unit
            } else {
                guard digit == nil, let index = kanjiDigits.firstIndex(of: character) else { return nil }
                digit = index
            }
        }
        return value + (digit ?? 0)
    }
}
