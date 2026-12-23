extension ConversionDictionary {
    /// A part of speech the text before a reading can end with, and how much less likely it is than the likeliest one
    struct Ending {
        var right: UInt16
        var cost: Int32
    }

    /// How much less likely a reading right after a kanji or katakana word goes on with the phrase than starts a new one.
    /// The word may be a verb without its ending, and the cost keeps particles from winning too often
    private static let nounCost: Int32 = 2_000
    /// The cost of a kana taken as part of a word written with kanji before it
    private static let okuriganaCost: Int32 = 4_000
    /// Endings less likely than this are left out
    private static let endingRange: Int32 = 3_000
    private static let maximumKana = 10

    /// What a text can end with. Particles and endings are written in kana, so the kana at the end are looked up as readings.
    /// Empty when the text ends with a symbol: what follows starts anew
    func endings(of text: [UInt16]) -> [Ending] {
        let kana = Array(text.suffix(Self.maximumKana).reversed().prefix { (0x3041...0x3096).contains($0) }.reversed())
        let before = text.dropLast(kana.count).last.flatMap(partOfSpeech(ofWordEndingWith:))
        guard !kana.isEmpty else {
            return before.map { [Ending(right: $0, cost: $0 == fallbackPOS.number ? 0 : Self.nounCost)] } ?? []
        }

        // The least cost of each part of speech ending at each position
        var columns = [[UInt16: Int32]](repeating: [:], count: kana.count + 1)
        columns[0][before ?? 0] = 0
        for start in kana.indices {
            var node = Self.root
            for end in start..<kana.count {
                guard let next = child(of: node, code: KanaCode.encode(kana[end])) else { break }
                node = next
                guard let words = words(at: node) else { continue }
                for word in words.start..<words.end where isWrittenAsRead(word) {
                    let left = leftID(ofWord: word)
                    var least = start == 0 ? Int32.max : Int32(start) * Self.okuriganaCost
                    for (right, cost) in columns[start] { least = min(least, cost + connectionCost(right: right, left: left)) }
                    let right = rightID(ofWord: word)
                    columns[end + 1][right] = min(columns[end + 1][right] ?? .max, least + cost(ofWord: word))
                }
            }
        }
        guard let last = columns.last, let least = last.values.min() else { return [] }
        return last.filter { $0.value < least + Self.endingRange }.map { Ending(right: $0.key, cost: $0.value - least) }
    }

    private func partOfSpeech(ofWordEndingWith unit: UInt16) -> UInt16? {
        switch unit {
        case 0x30...0x39, 0xFF10...0xFF19: fallbackPOS.number
        case 0x30A1...0x30FC, 0x3005, 0x4E00...0x9FFF, 0x41...0x5A, 0x61...0x7A: fallbackPOS.unknown
        default: nil
        }
    }
}
