import Foundation
import Syrinx

/// Builds a dictionary file from words and grammar tables.
public struct DictionaryBuilder {
    public struct Word {
        public var reading: String
        public var surface: String
        public var left: UInt16
        public var right: UInt16
        public var cost: Int

        public init(reading: String, surface: String, left: UInt16, right: UInt16, cost: Int) {
            self.reading = reading
            self.surface = surface
            self.left = left
            self.right = right
            self.cost = cost
        }
    }

    public var words: [Word] = []
    /// connection[right * posCount + left]
    public var connection: [Int16]
    public var posCount: Int
    public var startPenalties: [UInt16]
    public var endPenalties: [UInt16]
    /// The part-of-speech ids for characters that are in no word (anything else, digits, symbols)
    public var fallbackPOS: (unknown: UInt16, number: UInt16, symbol: UInt16) = (0, 0, 0)
    /// How the words the user registers inflect
    package var userForms: [UserForm] = []
    /// Symbols and their readings, the best first and the rare last
    public var symbols: [(reading: String, text: String, isRare: Bool)] = []
    /// Which words go together: the key and the weight of each feature (WordPairs)
    public var wordPairs: [(key: UInt32, weight: Int8)] = []
    /// What Training/statistics.cc writes
    public var statistics = Data()
    /// Whether a phrase ends between a word with the right id and one with the left id
    public var isPhraseBoundary: (_ right: Int, _ left: Int) -> Bool = { _, _ in false }

    public init(posCount: Int, connection: [Int16]) {
        precondition(connection.count == posCount * posCount)
        self.posCount = posCount
        self.connection = connection
        startPenalties = Array(repeating: 0, count: posCount)
        endPenalties = Array(repeating: 0, count: posCount)
    }

    public func build() -> Data {
        var sections: [DictionaryFormat.Section: Data] = [:]
        func set<T>(_ section: DictionaryFormat.Section, _ values: [T]) {
            sections[section] = values.withUnsafeBytes { Data($0) }
        }

        // Words by reading, cheapest first
        var sorted: [(codes: [UInt8], word: Word)] = words.compactMap { word in
            KanaCode.encode(word.reading).map { ($0, word) }
        }
        sorted.sort {
            if $0.codes != $1.codes { return $0.codes.lexicographicallyPrecedes($1.codes) }
            if $0.word.cost != $1.word.cost { return $0.word.cost < $1.word.cost }
            return $0.word.surface < $1.word.surface
        }
        var readings: [[UInt8]] = []
        var groups: [Range<Int>] = []
        for (index, item) in sorted.enumerated() {
            if readings.last == item.codes {
                groups[groups.count - 1] = groups[groups.count - 1].lowerBound..<(index + 1)
            } else {
                readings.append(item.codes)
                groups.append(index..<(index + 1))
            }
        }

        // The trie, breadth first. A node is a run of readings that share their first `depth` characters
        var trie = BitWriter()
        trie.append(true)
        trie.append(false)
        var ends = BitWriter()
        var labels: [UInt8] = [0]
        var readingOrder: [Int] = []
        var level: [Range<Int>] = [0..<readings.count]
        var depth = 0
        while !level.isEmpty {
            var next: [Range<Int>] = []
            for range in level {
                var index = range.lowerBound
                let isEnd = index < range.upperBound && readings[index].count == depth
                ends.append(isEnd)
                if isEnd {
                    readingOrder.append(index)
                    index += 1
                }
                while index < range.upperBound {
                    let start = index
                    let label = readings[start][depth]
                    while index < range.upperBound, readings[index][depth] == label { index += 1 }
                    trie.append(true)
                    labels.append(label)
                    next.append(start..<index)
                }
                trie.append(false)
            }
            level = next
            depth += 1
        }
        set(.trieBits, trie.words)
        set(.trieZeros, trie.ranks(of: false))
        set(.trieLabels, labels)
        set(.readingEndBits, ends.words)
        set(.readingEndRanks, ends.ranks(of: true))

        // Words in the order of the trie
        var starts: [UInt32] = []
        var wordPOS: [UInt16] = []
        var costs: [Int16] = []
        var surfaces: [UInt32] = []
        var pool: [UInt16] = []
        var poolOffsets: [String: UInt32] = [:]
        var pairs: [UInt16] = []
        var pairIndexes: [UInt32: UInt16] = [:]
        for reading in readingOrder {
            starts.append(UInt32(costs.count))
            for index in groups[reading] {
                let word = sorted[index].word
                let pair = UInt32(word.left) << 16 | UInt32(word.right)
                if pairIndexes[pair] == nil {
                    pairIndexes[pair] = UInt16(pairs.count / 2)
                    pairs += [word.left, word.right]
                }
                wordPOS.append(pairIndexes[pair]!)
                costs.append(Int16(clamping: word.cost))
                if word.surface == word.reading {
                    surfaces.append(DictionaryFormat.surfaceIsReading)
                } else if word.surface == word.reading.toKatakana {
                    surfaces.append(DictionaryFormat.surfaceIsKatakana)
                } else {
                    if poolOffsets[word.surface] == nil {
                        poolOffsets[word.surface] = UInt32(pool.count)
                        pool.append(UInt16(word.surface.utf16.count))
                        pool.append(contentsOf: word.surface.utf16)
                    }
                    surfaces.append(poolOffsets[word.surface]!)
                }
            }
        }
        starts.append(UInt32(costs.count))
        set(.readingStarts, starts)
        set(.wordPOS, wordPOS)
        set(.wordCosts, costs)
        set(.wordSurfaces, surfaces)
        set(.surfacePool, pool)
        set(.posPairs, pairs)
        set(.fallbackPOS, [fallbackPOS.unknown, fallbackPOS.number, fallbackPOS.symbol])
        set(.userForms, userForms.flatMap(\.encoded))
        let symbols = SymbolTable.encode(symbols)
        set(.symbolStarts, symbols.starts)
        set(.symbolPool, symbols.pool)

        let connection = Table(size: posCount) { self.connection[$0 * posCount + $1] }
        set(.connectionRows, connection.rows)
        set(.connectionColumns, connection.columns)
        set(.connectionCosts, connection.values)
        set(.startPenalties, startPenalties)
        set(.endPenalties, endPenalties)
        let boundary = Table(size: posCount) { isPhraseBoundary($0, $1) ? UInt8(1) : 0 }
        set(.boundaryRows, boundary.rows)
        set(.boundaryColumns, boundary.columns)
        set(.boundaryFlags, boundary.values)

        let features = wordPairs.sorted { $0.key < $1.key }
        set(.pairKeys, features.map(\.key))
        set(.pairWeights, features.map(\.weight))
        set(.pairStarts, features.isEmpty ? [] : WordPairs.starts(of: features.map(\.key)))

        sections[.statistics] = statistics

        var file = Data()
        func append(_ value: some FixedWidthInteger) {
            withUnsafeBytes(of: value.littleEndian) { file.append(contentsOf: $0) }
        }
        append(DictionaryFormat.magic)
        append(DictionaryFormat.version)
        func aligned(_ count: Int) -> Int { (count + 7) & ~7 }
        var offset = aligned(DictionaryFormat.headerSize)
        for section in DictionaryFormat.Section.allCases {
            append(UInt64(offset))
            append(UInt64(sections[section]!.count))
            offset = aligned(offset + sections[section]!.count)
        }
        for section in DictionaryFormat.Section.allCases {
            file.append(Data(count: aligned(file.count) - file.count))
            file.append(sections[section]!)
        }
        return file
    }
}

/// A square table with equal rows and equal columns stored once
private struct Table<Value: Hashable> {
    var rows: [UInt16] = []
    var columns: [UInt16] = []
    var values: [Value] = []

    init(size: Int, value: (Int, Int) -> Value) {
        var rowIndexes: [[Value]: UInt16] = [:]
        var distinctRows: [[Value]] = []
        for row in 0..<size {
            let values = (0..<size).map { value(row, $0) }
            if rowIndexes[values] == nil {
                rowIndexes[values] = UInt16(distinctRows.count)
                distinctRows.append(values)
            }
            rows.append(rowIndexes[values]!)
        }
        var columnIndexes: [[Value]: UInt16] = [:]
        var distinctColumns: [Int] = []
        for column in 0..<size {
            let values = distinctRows.map { $0[column] }
            if columnIndexes[values] == nil {
                columnIndexes[values] = UInt16(distinctColumns.count)
                distinctColumns.append(column)
            }
            columns.append(columnIndexes[values]!)
        }
        values = distinctRows.flatMap { row in distinctColumns.map { row[$0] } }
    }
}

private struct BitWriter {
    var words: [UInt64] = []
    private var count = 0

    mutating func append(_ bit: Bool) {
        if count % 64 == 0 { words.append(0) }
        if bit { words[count / 64] |= 1 << UInt64(count % 64) }
        count += 1
    }

    /// How many of the bits before each word are `bit`
    func ranks(of bit: Bool) -> [UInt32] {
        var total: UInt32 = 0
        return words.map { word in
            defer { total += UInt32(bit ? word.nonzeroBitCount : 64 - word.nonzeroBitCount) }
            return total
        }
    }
}
