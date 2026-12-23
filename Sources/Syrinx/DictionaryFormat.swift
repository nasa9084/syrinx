/// The layout of a compiled dictionary file. Everything is little endian and each section starts on an 8-byte boundary,
/// so the file can be mapped into memory and read in place.
///
///     magic, version: UInt32
///     sections: (offset: UInt64, byteCount: UInt64) for each Section
///     ...section data
package enum DictionaryFormat {
    package static let magic: UInt32 = 0x3144_5953  // "SYD1"
    package static let version: UInt32 = 2
    package static let headerSize = 8 + Section.allCases.count * 16

    package enum Section: Int, CaseIterable {
        /// The reading trie (LOUDS): "10" for a super root, then for each node in breadth-first order a 1 per child and a 0
        case trieBits
        /// Zeros in trieBits before each 64-bit word
        case trieZeros
        /// The character that leads to each node
        case trieLabels
        /// Whether a reading ends at each node, and the ends before each 64-bit word
        case readingEndBits
        case readingEndRanks
        /// The first word of each reading (one more at the end)
        case readingStarts
        /// The words, cheapest first in each reading
        case wordPOS
        case wordCosts
        case wordSurfaces
        /// The distinct surfaces: a length, then that many UTF-16 units
        case surfacePool
        /// The (left id, right id) pairs wordPOS points to
        case posPairs
        /// The part-of-speech ids for characters that are in no word (anything else, digits, symbols) and for nouns the user registered
        case fallbackPOS
        /// The connection costs: right id → row, left id → column, rows × columns
        case connectionRows
        case connectionColumns
        case connectionCosts
        /// What to add for a word at the start or the end of the text
        case startPenalties
        case endPenalties
        /// Whether a phrase (bunsetsu) ends between two words: right id → row, left id → column, rows × columns
        case boundaryRows
        case boundaryColumns
        case boundaryFlags
    }

    /// Values of wordSurfaces for words written as their reading, so that they take no room in the pool
    package static let surfaceIsReading: UInt32 = 0xFFFF_FFFF
    package static let surfaceIsKatakana: UInt32 = 0xFFFF_FFFE
}
