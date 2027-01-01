/// The keys of a romaji keyboard, and what they write
package enum RomajiKeys {
    /// What runs of keys write. Each key leads from a node to another, and a whole run to what it writes
    private struct Trie {
        /// For each node, the node after each of the 128 keys, or 0
        var next = [UInt16](repeating: 0, count: 128)
        var kana: [[UInt16]] = [[]]
    }
    private static let trie: Trie = {
        var table: [String: String] = [:]
        let vowels = ["a", "i", "u", "e", "o"]
        func add(_ consonants: String, _ row: String) {
            for (vowel, kana) in zip(vowels, row.split(separator: " ", omittingEmptySubsequences: false)) where kana != "-" {
                table[consonants + vowel] = String(kana)
            }
        }
        let rows = [
            ("", "あ い う え お"), ("k", "か き く け こ"), ("s", "さ し す せ そ"), ("t", "た ち つ て と"), ("n", "な に ぬ ね の"), ("h", "は ひ ふ へ ほ"),
            ("m", "ま み む め も"), ("y", "や い ゆ いぇ よ"), ("r", "ら り る れ ろ"), ("w", "わ うぃ う うぇ を"), ("g", "が ぎ ぐ げ ご"), ("z", "ざ じ ず ぜ ぞ"),
            ("d", "だ ぢ づ で ど"), ("b", "ば び ぶ べ ぼ"), ("p", "ぱ ぴ ぷ ぺ ぽ"), ("f", "ふぁ ふぃ ふ ふぇ ふぉ"), ("j", "じゃ じ じゅ じぇ じょ"),
            ("v", "ゔぁ ゔぃ ゔ ゔぇ ゔぉ"), ("sh", "しゃ し しゅ しぇ しょ"), ("ch", "ちゃ ち ちゅ ちぇ ちょ"), ("ts", "つぁ つぃ つ つぇ つぉ"), ("th", "てゃ てぃ てゅ てぇ てょ"),
            ("dh", "でゃ でぃ でゅ でぇ でょ"), ("tw", "とぁ とぃ とぅ とぇ とぉ"), ("dw", "どぁ どぃ どぅ どぇ どぉ"), ("wh", "うぁ うぃ う うぇ うぉ"), ("c", "か し く せ こ"),
            ("q", "くぁ くぃ く くぇ くぉ"), ("x", "ぁ ぃ ぅ ぇ ぉ"), ("l", "ぁ ぃ ぅ ぇ ぉ"), ("xy", "ゃ ぃ ゅ ぇ ょ"), ("ly", "ゃ ぃ ゅ ぇ ょ"), ("xt", "- - っ - -"), ("lt", "- - っ - -"),
            ("xts", "- - っ - -"), ("lts", "- - っ - -"),
        ]
        for (consonants, row) in rows { add(consonants, row) }
        for (consonants, first) in [
            ("k", "き"), ("s", "し"), ("z", "じ"), ("t", "ち"), ("c", "ち"), ("d", "ぢ"), ("n", "に"), ("h", "ひ"), ("b", "び"), ("p", "ぴ"), ("m", "み"), ("r", "り"), ("g", "ぎ"),
            ("j", "じ"), ("f", "ふ"), ("v", "ゔ"),
        ] { add(consonants + "y", "ゃ ぃ ゅ ぇ ょ".split(separator: " ").map { first + $0 }.joined(separator: " ")) }
        table["nn"] = "ん"
        table["xn"] = "ん"
        table["n'"] = "ん"
        for (key, symbol) in [("-", "ー"), (",", "、"), (".", "。"), ("?", "？"), ("!", "！"), ("[", "「"), ("]", "」"), ("/", "・"), ("~", "〜"), ("(", "（"), (")", "）")] {
            table[key] = symbol
        }
        var trie = Trie()
        for (keys, text) in table {
            var node = 0
            for key in keys.utf8 {
                let place = node * 128 + Int(key)
                if trie.next[place] == 0 {
                    trie.next[place] = UInt16(trie.kana.count)
                    trie.next += [UInt16](repeating: 0, count: 128)
                    trie.kana.append([])
                }
                node = Int(trie.next[place])
            }
            trie.kana[node] = Array(text.utf16)
        }
        return trie
    }()

    package static func isLetter(_ key: UInt8) -> Bool { (0x61...0x7A).contains(key) }

    /// The kana the keys write. Letters that write nothing stay as they are. `isWhole` if there are none
    package static func convert(_ keys: [UInt8]) -> (kana: [UInt16], isWhole: Bool) {
        let trie = trie
        var result: [UInt16] = []
        result.reserveCapacity(keys.count)
        var isWhole = true
        var index = 0
        while index < keys.count {
            let key = keys[index]
            // The longest run that writes something
            var (node, length, found) = (0, 0, 0)
            for end in index..<keys.count {
                node = keys[end] < 128 ? Int(trie.next[node * 128 + Int(keys[end])]) : 0
                if node == 0 { break }
                if !trie.kana[node].isEmpty { (length, found) = (end - index + 1, node) }
            }
            if length > 0 {
                result += trie.kana[found]
                index += length
            } else if isLetter(key), index + 1 < keys.count, keys[index + 1] == key {
                result.append(0x3063)  // っ
                index += 1
            } else if key == 0x74, index + 2 < keys.count, keys[index + 1] == 0x63, keys[index + 2] == 0x68 {  // tch
                result.append(0x3063)
                index += 1
            } else if key == 0x6E {
                result.append(0x3093)  // ん before another consonant, or at the end
                index += 1
            } else {
                result.append(UInt16(key))
                isWhole = isWhole && !isLetter(key)
                index += 1
            }
        }
        return (result, isWhole)
    }

    private static let keyboard = ["1234567890-", "qwertyuiop[", "asdfghjkl;", "zxcvbnm,./"].map { Array($0.utf8) }
    /// The letters around each letter
    package static let neighbors: [UInt8: [UInt8]] = {
        var places: [(key: UInt8, x: Double, y: Double)] = []
        for (y, row) in keyboard.enumerated() {
            for (x, key) in row.enumerated() { places.append((key, Double(x) + [0, 0.5, 0.75, 1.25][y], Double(y))) }
        }
        var result: [UInt8: [UInt8]] = [:]
        for place in places {
            result[place.key] = places.filter { other in
                let (dx, dy) = (other.x - place.x, other.y - place.y)
                return other.key != place.key && dx * dx + dy * dy < 1.7 && (isLetter(other.key) || other.key == 0x2D)
            }.map(\.key)
        }
        return result
    }()
}

/// What may have been meant by keys with a slip in them
struct KeySlip {
    enum Kind: Int {
        case swapped, neighbor, missing, doubled, extra

        /// How much cheaper the meant reading must be than the typed one
        var cost: Int32 { Self.costs[rawValue] }
        private static let costs: [Int32] = [5_500, 6_000, 5_000, 6_000, 8_300]
        /// The same while only the costs of the words are known, to choose which readings to try
        var firstCost: Int32 { Self.firstCosts[rawValue] }
        private static let firstCosts: [Int32] = [2_200, 3_000, 2_300, 3_000, 3_700]
    }
    /// For letters that write nothing by themselves
    static let leftoverCost: Int32 = 30_000
    static let triedReadings = 6
    var reading: [UInt16]
    var kind: Kind
    /// Where the first changed key is
    var position: Int

    /// Each reading that one slip would turn into these keys, once, ordered by where they begin to differ
    static func candidates(for keys: [UInt8], besides typed: [UInt16]) -> [KeySlip] {
        var seen: Set<[UInt16]> = [typed]
        var found: [KeySlip] = []
        func add(_ new: [UInt8], _ kind: Kind, _ position: Int) {
            let (kana, isWhole) = RomajiKeys.convert(new)
            if isWhole, !kana.isEmpty, seen.insert(kana).inserted { found.append(KeySlip(reading: kana, kind: kind, position: position)) }
        }
        for index in keys.indices {
            let key = keys[index]
            guard RomajiKeys.isLetter(key) || key == 0x2D else { continue }
            if index + 1 < keys.count, keys[index + 1] != key, RomajiKeys.isLetter(keys[index + 1]) {
                var new = keys
                new.swapAt(index, index + 1)
                add(new, .swapped, index)
            }
            var shorter = keys
            shorter.remove(at: index)
            let around = [index > 0 ? keys[index - 1] : 0, index + 1 < keys.count ? keys[index + 1] : 0]
            add(shorter, around.contains(key) ? .doubled : .extra, index)
            for other in RomajiKeys.neighbors[key] ?? [] {
                var new = keys
                new[index] = other
                add(new, .neighbor, index)
            }
        }
        for index in 0...keys.count {
            for key in Array("abcdefghijkmnoprstuwyz-".utf8) {
                var new = keys
                new.insert(key, at: index)
                add(new, .missing, index)
            }
        }
        return found.sorted { $0.position < $1.position }
    }
}

