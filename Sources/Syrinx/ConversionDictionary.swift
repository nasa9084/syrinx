import Foundation

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif

/// A compiled dictionary, mapped into memory. The pages are clean and file-backed, so the system can drop them at any time.
public final class ConversionDictionary: @unchecked Sendable {
    public enum LoadError: Error {
        case notADictionary
        case unsupportedVersion(UInt32)
        case truncated
        /// The system could not open or map the file (errno)
        case unreadable(Int32)
    }

    struct WordRange {
        var start: Int
        var end: Int
    }

    private let file: MappedFile
    private let trieBits: UnsafeBufferPointer<UInt64>
    private let trieZeros: UnsafeBufferPointer<UInt32>
    private let trieLabels: UnsafeBufferPointer<UInt8>
    private let readingEndBits: UnsafeBufferPointer<UInt64>
    private let readingEndRanks: UnsafeBufferPointer<UInt32>
    private let readingStarts: UnsafeBufferPointer<UInt32>
    private let wordPOS: UnsafeBufferPointer<UInt16>
    private let wordCosts: UnsafeBufferPointer<Int16>
    private let wordSurfaces: UnsafeBufferPointer<UInt32>
    private let surfacePool: UnsafeBufferPointer<UInt16>
    private let posPairs: UnsafeBufferPointer<UInt16>
    /// The part-of-speech ids for characters that are in no word
    let fallbackPOS: (unknown: UInt16, number: UInt16, symbol: UInt16)
    let userForms: [UserForm]
    let symbols: SymbolTable
    let wordPairs: WordPairs
    let statistics: Statistics?
    private let connectionRows: UnsafeBufferPointer<UInt16>
    private let connectionColumns: UnsafeBufferPointer<UInt16>
    private let connectionCosts: UnsafeBufferPointer<Int16>
    private let startPenalties: UnsafeBufferPointer<UInt16>
    private let endPenalties: UnsafeBufferPointer<UInt16>
    private let boundaryRows: UnsafeBufferPointer<UInt16>
    private let boundaryColumns: UnsafeBufferPointer<UInt16>
    private let boundaryFlags: UnsafeBufferPointer<UInt8>
    private let connectionWidth: Int
    private let boundaryWidth: Int

    /// The number of part-of-speech ids
    var posCount: Int { connectionColumns.count }

    public init(contentsOf url: URL) throws {
        let file = try MappedFile(path: url.path(percentEncoded: false))
        let base = file.start
        guard file.count >= DictionaryFormat.headerSize,
            base.loadUnaligned(as: UInt32.self) == DictionaryFormat.magic
        else { throw LoadError.notADictionary }
        let version = base.loadUnaligned(fromByteOffset: 4, as: UInt32.self)
        guard version == DictionaryFormat.version else { throw LoadError.unsupportedVersion(version) }

        func section<T>(_ section: DictionaryFormat.Section, _: T.Type = T.self) throws -> UnsafeBufferPointer<T> {
            let entry = 8 + section.rawValue * 16
            let offset = base.loadUnaligned(fromByteOffset: entry, as: UInt64.self)
            let count = base.loadUnaligned(fromByteOffset: entry + 8, as: UInt64.self)
            let (end, overflow) = offset.addingReportingOverflow(count)
            guard !overflow, end <= UInt64(file.count), offset % 8 == 0 else { throw LoadError.truncated }
            return UnsafeBufferPointer(
                start: (base + Int(offset)).assumingMemoryBound(to: T.self), count: Int(count) / MemoryLayout<T>.stride)
        }
        trieBits = try section(.trieBits)
        trieZeros = try section(.trieZeros)
        trieLabels = try section(.trieLabels)
        readingEndBits = try section(.readingEndBits)
        readingEndRanks = try section(.readingEndRanks)
        readingStarts = try section(.readingStarts)
        wordPOS = try section(.wordPOS)
        wordCosts = try section(.wordCosts)
        wordSurfaces = try section(.wordSurfaces)
        surfacePool = try section(.surfacePool)
        posPairs = try section(.posPairs)
        let fallback = try section(.fallbackPOS, UInt16.self)
        guard fallback.count == 3 else { throw LoadError.truncated }
        fallbackPOS = (fallback[0], fallback[1], fallback[2])
        userForms = try UserForm.read(try section(.userForms))
        symbols = SymbolTable(starts: try section(.symbolStarts), pool: try section(.symbolPool))
        wordPairs = WordPairs(
            keys: try section(.pairKeys), weights: try section(.pairWeights), starts: try section(.pairStarts))
        guard wordPairs.weights.count == wordPairs.keys.count,
            wordPairs.keys.isEmpty || wordPairs.starts.count == 1 << WordPairs.bucketBits + 1
        else { throw LoadError.truncated }
        let statistics = try section(.statistics, UInt8.self)
        self.statistics = Statistics(UnsafeRawBufferPointer(statistics))
        guard statistics.isEmpty || self.statistics != nil else { throw LoadError.truncated }
        connectionRows = try section(.connectionRows)
        connectionColumns = try section(.connectionColumns)
        connectionCosts = try section(.connectionCosts)
        startPenalties = try section(.startPenalties)
        endPenalties = try section(.endPenalties)
        boundaryRows = try section(.boundaryRows)
        boundaryColumns = try section(.boundaryColumns)
        boundaryFlags = try section(.boundaryFlags)
        connectionWidth = Int(connectionColumns.max() ?? 0) + 1
        boundaryWidth = Int(boundaryColumns.max() ?? 0) + 1
        self.file = file
    }

    /// Ask the system to read the file into memory ahead of use. Without it, the first conversions wait for storage each time
    /// they touch a new part of the dictionary. May itself wait for storage, so call it away from the main thread
    public func prefetch() {
        file.prefetch()
    }

    // MARK: - Readings

    /// The start of every reading
    static let root: UInt32 = 0

    /// The node one character further, or nil if no reading continues that way
    func child(of node: UInt32, code: UInt8) -> UInt32? {
        guard code != 0 else { return nil }
        // The children of a node follow the zero that ends the node before it
        var position = positionOfZero(Int(node)) + 1
        var child = position - Int(node) - 1  // The ones before `position` = the positions − the zeros
        while trieBits[position >> 6] >> UInt64(position & 63) & 1 == 1 {
            let label = trieLabels[child]
            if label == code { return UInt32(child) }
            if label > code { return nil }
            position += 1
            child += 1
        }
        return nil
    }

    // MARK: - Readings that go on

    /// The best words whose readings begin with `prefix` and go on, by `cost` (nil leaves a word out) on top of their own
    func words(beginningWith prefix: [UInt16], limit: Int, cost: (_ left: UInt16, _ right: UInt16) -> Int32) -> [(word: Int, cost: Int32)] {
        guard var node = Optional(Self.root), !prefix.isEmpty else { return [] }
        for unit in prefix {
            guard let next = child(of: node, code: KanaCode.encode(unit)) else { return [] }
            node = next
        }
        var best: [(word: Int, cost: Int32)] = []
        // The same for every word with the same part of speech
        var costs = [Int32?](repeating: nil, count: posPairs.count / 2)
        // The nodes are numbered level by level, so those below one node are next to each other in each level, and so are their words
        var level = firstChild(of: Int(node))..<firstChild(of: Int(node) + 1)
        while !level.isEmpty {
            let words = Int(readingStarts[readings(before: level.lowerBound)])..<Int(readingStarts[readings(before: level.upperBound)])
            for word in words {
                let own = Int32(wordCosts[word])
                // Most words are far too rare. No connection makes up for much
                if best.count == limit, own - 3_000 >= best[limit - 1].cost { continue }
                let pos = Int(wordPOS[word])
                let more = costs[pos] ?? cost(posPairs[pos * 2], posPairs[pos * 2 + 1])
                costs[pos] = more
                let total = own + more
                if best.count == limit, total >= best[limit - 1].cost { continue }
                let index = best.firstIndex { $0.cost > total } ?? best.count
                best.insert((word, total), at: index)
                if best.count > limit { best.removeLast() }
            }
            level = firstChild(of: level.lowerBound)..<firstChild(of: level.upperBound)
        }
        return best
    }

    /// The first child of a node, or where it would be
    private func firstChild(of node: Int) -> Int { positionOfZero(node) - node }

    /// How many readings end at the nodes before one
    private func readings(before node: Int) -> Int {
        guard node >> 6 < readingEndBits.count else { return readingStarts.count - 1 }
        return Int(readingEndRanks[node >> 6]) + (readingEndBits[node >> 6] & (1 << UInt64(node & 63) - 1)).nonzeroBitCount
    }

    func reading(ofWord word: Int) -> [UInt16] {
        // The last reading that starts at or before the word, then the node where it ends
        let reading = lastIndex(in: 0..<readingStarts.count) { Int(readingStarts[$0]) <= word }
        let part = lastIndex(in: 0..<readingEndRanks.count) { Int(readingEndRanks[$0]) <= reading }
        var node = part * 64 + Self.position(ofOne: reading - Int(readingEndRanks[part]), in: readingEndBits[part])
        var units: [UInt16] = []
        while node > 0 {
            units.append(KanaCode.decode(trieLabels[node]))
            // The one that stands for the node. The zeros before it are the nodes up to its parent
            let part = lastIndex(in: 0..<trieZeros.count) { $0 * 64 - Int(trieZeros[$0]) <= node }
            let one = Self.position(ofOne: node - (part * 64 - Int(trieZeros[part])), in: trieBits[part])
            node = part * 64 + one - node - 1
        }
        return units.reversed()
    }

    private func lastIndex(in range: Range<Int>, where holds: (Int) -> Bool) -> Int {
        var low = range.lowerBound
        var high = range.upperBound
        while high - low > 1 {
            let middle = (low + high) / 2
            if holds(middle) { low = middle } else { high = middle }
        }
        return low
    }

    private static func position(ofOne index: Int, in bits: UInt64) -> Int {
        var bits = bits
        for _ in 0..<index { bits &= bits - 1 }
        return bits.trailingZeroBitCount
    }

    private func positionOfZero(_ index: Int) -> Int {
        // The last word with at most `index` zeros before it
        var low = 0
        var high = trieZeros.count
        while high - low > 1 {
            let middle = (low + high) / 2
            if trieZeros[middle] <= index { low = middle } else { high = middle }
        }
        var zeros = ~trieBits[low]
        for _ in 0..<(index - Int(trieZeros[low])) { zeros &= zeros - 1 }
        return low * 64 + zeros.trailingZeroBitCount
    }

    /// The words whose reading ends at the node
    func words(at node: UInt32) -> WordRange? {
        let index = Int(node)
        let bits = readingEndBits[index >> 6]
        let bit = UInt64(1) << UInt64(index & 63)
        guard bits & bit != 0 else { return nil }
        let reading = Int(readingEndRanks[index >> 6]) + (bits & (bit - 1)).nonzeroBitCount
        return WordRange(start: Int(readingStarts[reading]), end: Int(readingStarts[reading + 1]))
    }

    func words(for reading: [UInt16]) -> WordRange? {
        var node = Self.root
        for unit in reading {
            guard let next = child(of: node, code: KanaCode.encode(unit)) else { return nil }
            node = next
        }
        return words(at: node)
    }

    // MARK: - Words

    func leftID(ofWord word: Int) -> UInt16 { posPairs[Int(wordPOS[word]) * 2] }
    func rightID(ofWord word: Int) -> UInt16 { posPairs[Int(wordPOS[word]) * 2 + 1] }
    func cost(ofWord word: Int) -> Int32 { Int32(wordCosts[word]) }

    func isWrittenAsRead(_ word: Int) -> Bool { wordSurfaces[word] == DictionaryFormat.surfaceIsReading }

    func appendSurface(ofWord word: Int, reading: ArraySlice<UInt16>, to text: inout [UInt16]) {
        switch wordSurfaces[word] {
        case DictionaryFormat.surfaceIsReading:
            text.append(contentsOf: reading)
        case DictionaryFormat.surfaceIsKatakana:
            text.append(contentsOf: reading.lazy.map(katakana))
        case let offset:
            let start = Int(offset) + 1
            text.append(contentsOf: surfacePool[start..<(start + Int(surfacePool[Int(offset)]))])
        }
    }

    // MARK: - Grammar

    /// The cost of a word with `left` following one with `right`
    func connectionCost(right: UInt16, left: UInt16) -> Int32 {
        Int32(connectionCosts[Int(connectionRows[Int(right)]) * connectionWidth + Int(connectionColumns[Int(left)])])
    }
    func startPenalty(left: UInt16) -> Int32 { Int32(startPenalties[Int(left)]) }
    func endPenalty(right: UInt16) -> Int32 { Int32(endPenalties[Int(right)]) }
    func isPhraseBoundary(right: UInt16, left: UInt16) -> Bool {
        boundaryFlags[Int(boundaryRows[Int(right)]) * boundaryWidth + Int(boundaryColumns[Int(left)])] != 0
    }
}

/// A file mapped read-only. Foundation's mapped data is not used because it reads the whole file into memory on Linux.
private final class MappedFile {
    let start: UnsafeRawPointer
    let count: Int
    private let path: String

    init(path: String) throws {
        self.path = path
        let descriptor = open(path, O_RDONLY)
        guard descriptor >= 0 else { throw ConversionDictionary.LoadError.unreadable(errno) }
        defer { close(descriptor) }
        var status = stat()
        guard fstat(descriptor, &status) == 0 else { throw ConversionDictionary.LoadError.unreadable(errno) }
        count = Int(status.st_size)
        guard count > 0 else { throw ConversionDictionary.LoadError.notADictionary }
        guard let address = mmap(nil, count, PROT_READ, MAP_PRIVATE, descriptor, 0), address != MAP_FAILED else {
            throw ConversionDictionary.LoadError.unreadable(errno)
        }
        start = UnsafeRawPointer(address)
    }

    /// Reads the whole file, which leaves it in the system's cache, where the mapping finds it. The system may ignore a mere
    /// advice (madvise)
    func prefetch() {
        let descriptor = open(path, O_RDONLY)
        guard descriptor >= 0 else { return }
        defer { close(descriptor) }
        withUnsafeTemporaryAllocation(byteCount: 1 << 18, alignment: 16) { buffer in
            while read(descriptor, buffer.baseAddress, buffer.count) > 0 {}
        }
    }

    deinit { munmap(UnsafeMutableRawPointer(mutating: start), count) }
}
