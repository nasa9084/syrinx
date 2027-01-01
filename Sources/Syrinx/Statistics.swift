import Foundation

/// How often characters follow each other, and words are near each other, in many sentences (Training/statistics.cc).
///
/// Both are kept in `FuseMap`s, which hold no text and answer wrongly once in a few thousand times.
package struct Statistics {
    private let grams: FuseMap
    /// log10 of how likely a character is after those before it, and of what is left for the characters not seen there
    private let probabilities: UnsafeBufferPointer<Float>
    private let backoffs: UnsafeBufferPointer<Float>
    private let pairs: FuseMap
    private let affinities: UnsafeBufferPointer<Float>

    private static let magic: UInt32 = 0x5354_4154
    private static let version: UInt32 = 1
    static let order = 6

    /// nil if the bytes are not what Training/statistics.cc writes
    package init?(_ bytes: UnsafeRawBufferPointer) {
        guard bytes.count >= 8, bytes.loadUnaligned(as: UInt32.self) == Self.magic,
            bytes.loadUnaligned(fromByteOffset: 4, as: UInt32.self) == Self.version else { return nil }
        var offset = 8
        func floats(_ count: Int) -> UnsafeBufferPointer<Float>? {
            guard count * 4 <= bytes.count - offset else { return nil }
            defer { offset += count * 4 }
            return UnsafeBufferPointer(start: (bytes.baseAddress! + offset).assumingMemoryBound(to: Float.self), count: count)
        }
        guard let grams = FuseMap(bytes, at: &offset),
            let probabilities = floats(1 << grams.valueBits), let backoffs = floats(1 << grams.valueBits),
            let pairs = FuseMap(bytes, at: &offset), let affinities = floats(1 << pairs.valueBits) else { return nil }
        (self.grams, self.probabilities, self.backoffs) = (grams, probabilities, backoffs)
        (self.pairs, self.affinities) = (pairs, affinities)
    }

    static func mix(_ value: UInt64) -> UInt64 {
        var hash = value
        hash ^= hash >> 32
        hash &*= 0x9E37_79B9_7F4A_7C15
        hash ^= hash >> 29
        hash &*= 0xBF58_476D_1CE4_E5B9
        hash ^= hash >> 32
        return hash
    }

    /// Compares the ways to write one reading coming after the same text
    final class Scorer {
        /// What each says, in units of cost (fitted to sentences that are not counted)
        private static let gramWeight: Float = 640
        private static let nearWeight: Float = 120
        private static let averageWeight: Float = 220
        private static let farWeight: Float = 240
        private static let contextWeight: Float = 1_200
        /// How far apart two words may be
        private static let distance = 60

        private let statistics: Statistics
        private let history: [UInt16]
        /// A word alone may not be the start of a sentence, as the statistics would have it
        private let isAlone: Bool
        private static let longestWord = 6
        private let context: [Topic]
        private var gramCache = [Gram](repeating: Gram(), count: 1 << 11)
        private var pairCache = [(key: UInt64, value: Float)](repeating: (0, 0), count: 1 << 12)

        private static let start: UInt16 = 1
        /// Stands for a word of the user's, which the statistics may have never seen. No character has this number
        static let userWord: UInt16 = 0xFFFF
        private static let userWordLikelihood: Float = -1
        private static let sentenceEnds = UnitSet("。？！?!".utf16)

        /// `count`: how long the reading is
        init(_ statistics: Statistics, after line: [UInt16], count: Int) {
            self.statistics = statistics
            isAlone = line.isEmpty && count <= Self.longestWord
            let line = WordPairs.withoutNumbers(Array(line.suffix(Self.distance)))
            let sentence = line.lastIndex(where: Self.sentenceEnds.contains).map { line[($0 + 1)...] } ?? line[...]
            history = [Self.start] + sentence
            context = Self.topics(of: line, startingAt: -line.count)
        }

        /// How much dearer the statistics make a text
        func cost(of text: [UInt16]) -> Int32 {
            let text = WordPairs.withoutNumbers(text)
            var near: Float = 0
            var far: Float = 0
            var average: Float = 0
            let topics = Self.topics(of: text, startingAt: 0)
            if !topics.isEmpty {
                var (sum, count, contextSum, contextCount): (Float, Float, Float, Float) = (0, 0, 0, 0)
                for (index, topic) in topics.enumerated() {
                    for other in topics[..<index] where topic.end - other.end <= Self.distance && topic.hash != other.hash {
                        let affinity = affinity(topic.hash, other.hash)
                        if affinity > 0 { sum += affinity } else { far += affinity }
                        count += 1
                    }
                    for other in context where topic.end - other.end <= Self.distance && topic.hash != other.hash {
                        contextSum += max(0, affinity(topic.hash, other.hash))
                        contextCount += 1
                    }
                }
                near = sum
                average = Self.averageWeight * sum / max(1, count).squareRoot() + Self.contextWeight * contextSum / max(1, contextCount).squareRoot()
            }
            let gramWeight = isAlone ? Self.gramWeight / 2 : Self.gramWeight
            return Int32(-gramWeight * likelihood(of: text) - Self.nearWeight * near - Self.farWeight * far - average)
        }

        // MARK: - Characters

        /// What is known of a character after the five before it
        private struct Gram {
            var key: UInt64 = 0
            /// log10 of how likely the character is
            var likelihood: Float = 0
            /// What is left for the characters not seen after the last 1, 2... characters, this one included
            var backoffs = SIMD8<Float>(repeating: 0)
        }

        private func likelihood(of text: [UInt16]) -> Float {
            var units = Array(history.suffix(Statistics.order))
            units.reserveCapacity(units.count + text.count)
            var sentenceStart = 0
            var last = Gram()
            for index in units.indices { last = gram(endingAt: index, of: units, from: 0, after: last) }
            var sum: Float = 0
            for unit in text {
                if unit == Self.userWord {
                    // Nothing is known of what comes after it either
                    sum += Self.userWordLikelihood
                    sentenceStart = units.count
                    last = Gram()
                    continue
                }
                let unit: UInt16 = switch unit {
                case 0x2C: 0x3001
                case 0x21: 0xFF01
                case 0x3F: 0xFF1F
                case 0x25: 0xFF05
                default: unit
                }
                units.append(unit)
                last = gram(endingAt: units.count - 1, of: units, from: sentenceStart, after: last)
                sum += last.likelihood
                // Sentences were counted one by one
                if Self.sentenceEnds.contains(unit) {
                    sentenceStart = units.count
                    units.append(Self.start)
                    last = gram(endingAt: sentenceStart, of: units, from: sentenceStart, after: Gram())
                }
            }
            return sum
        }

        private func gram(endingAt last: Int, of units: [UInt16], from start: Int, after previous: Gram) -> Gram {
            let count = min(Statistics.order, last - start + 1)
            var hashes = SIMD8<UInt64>(repeating: 0)
            var hash: UInt64 = 0
            for length in 0..<count {
                hash = Self.step(hash, units[last - length])
                hashes[length] = hash
            }
            let slot = Int(hash >> 53)
            if gramCache[slot].key == hash { return gramCache[slot] }
            // The longest sequence that was kept, and what the longer ones before the character leave for the rest
            var gram = Gram(key: hash)
            var (probability, backoff): (Float, Float) = (-7, 0)
            for length in 0..<count {
                if length > 0 { backoff += previous.backoffs[length - 1] }
                if let code = statistics.grams[hashes[length]] {
                    (probability, backoff) = (statistics.probabilities[Int(code)], 0)
                    gram.backoffs[length] = statistics.backoffs[Int(code)]
                }
            }
            gram.likelihood = probability + backoff
            gramCache[slot] = gram
            return gram
        }

        private static func step(_ hash: UInt64, _ unit: UInt16) -> UInt64 { mix(hash &* 31 &+ UInt64(unit) &+ 1) }

        // MARK: - Words

        /// A word that says what a sentence is about: two kanji in a row, a kanji alone, or a word in katakana
        struct Topic {
            var hash: UInt64
            var end: Int
        }

        private func affinity(_ one: UInt64, _ other: UInt64) -> Float {
            let key = mix(min(one, other) &* 31 &+ max(one, other))
            let slot = Int(key >> 52)
            if pairCache[slot].key == key { return pairCache[slot].value }
            let value = statistics.pairs[key].map { statistics.affinities[Int($0)] } ?? 0
            pairCache[slot] = (key, value)
            return value
        }

        private static func topics(of units: [UInt16], startingAt offset: Int) -> [Topic] {
            func isKanji(_ unit: UInt16) -> Bool { (0x4E00...0x9FFF).contains(unit) || unit == 0x3005 }
            func isKatakana(_ unit: UInt16) -> Bool { (0x30A1...0x30FF).contains(unit) }
            var topics: [Topic] = []
            func add(_ range: Range<Int>) {
                var hash: UInt64 = 1_469_598_103_934_665_603
                for unit in units[range] { hash = (hash ^ UInt64(unit)) &* 1_099_511_628_211 }
                topics.append(Topic(hash: mix(hash), end: offset + range.upperBound))
            }
            var start = 0
            while start < units.count {
                var end = start + 1
                if isKanji(units[start]) {
                    while end < units.count, isKanji(units[end]) { end += 1 }
                    if end - start == 1, start > 0, units[start - 1] == 0x30 {
                        // 0本 is not a book
                        add((start - 1)..<end)
                    } else if end - start <= 2 { add(start..<end) } else { for index in start..<(end - 1) { add(index..<(index + 2)) } }
                } else if isKatakana(units[start]) {
                    while end < units.count, isKatakana(units[end]) { end += 1 }
                    if end - start > 1 { add(start..<end) }
                }
                start = end
            }
            return topics
        }
    }
}

/// A map from hashes to small numbers in hardly more room than the numbers and a mark for each: a binary fuse filter
/// (Graf and Lemire, 2022). A key that is not in it seems to be once in 2^(bits of the mark) times
struct FuseMap {
    private let seed: UInt64
    private let segment: UInt64
    private let segments: UInt64
    private let markBits: UInt64
    let valueBits: UInt64
    private let slots: UnsafeRawPointer

    init?(_ bytes: UnsafeRawBufferPointer, at offset: inout Int) {
        guard bytes.count - offset >= 48 else { return nil }
        let header = (0..<6).map { bytes.loadUnaligned(fromByteOffset: offset + $0 * 8, as: UInt64.self) }
        offset += 48
        (seed, segment, segments, markBits, valueBits) = (header[0], header[1], header[2], header[3], header[4])
        guard segment.nonzeroBitCount == 1, segment <= 1 << 20, (1...1 << 20).contains(segments), markBits <= 16, (1...12).contains(valueBits), markBits + valueBits <= 25,
            header[5] <= UInt64(bytes.count - offset), (segments + 2) * segment * (markBits + valueBits) / 8 + 8 <= header[5] else { return nil }
        slots = bytes.baseAddress! + offset
        offset += Int(header[5])
    }

    subscript(key: UInt64) -> UInt32? {
        let hash = Statistics.mix(key &+ seed)
        let first = hash.multipliedFullWidth(by: segment * segments).high
        let second = (first + segment) ^ (hash >> 18 & (segment - 1))
        let third = (first + 2 * segment) ^ (hash & (segment - 1))
        let found = slot(first) ^ slot(second) ^ slot(third)
        let value = found & (1 << valueBits - 1)
        return found >> valueBits & (1 << markBits - 1) == UInt32(truncatingIfNeeded: hash >> 20) & (1 << markBits - 1) ? value : nil
    }

    private func slot(_ index: UInt64) -> UInt32 {
        let bit = index * (markBits + valueBits)
        return UInt32(littleEndian: slots.loadUnaligned(fromByteOffset: Int(bit / 8), as: UInt32.self)) >> UInt32(bit % 8)
    }
}
