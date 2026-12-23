/// The symbols by reading, such as → for やじるし. Read in place from the dictionary file.
package struct SymbolTable {
    let starts: UnsafeBufferPointer<UInt32>
    let pool: UnsafeBufferPointer<UInt16>

    /// The symbols for exactly this reading, the best first, and how many of them are not rare
    func symbols(for reading: [UInt16]) -> (texts: [[UInt16]], commonCount: Int) {
        let key = reading.map(Self.normalized)
        var low = 0
        var high = starts.count
        while low < high {
            let middle = (low + high) / 2
            if text(at: Int(starts[middle])).lexicographicallyPrecedes(key) { low = middle + 1 } else { high = middle }
        }
        guard low < starts.count else { return ([], 0) }
        var position = Int(starts[low])
        guard text(at: position).elementsEqual(key) else { return ([], 0) }
        position += key.count + 1
        let count = Int(pool[position])
        let commonCount = Int(pool[position + 1])
        position += 2
        let texts = (0..<count).map { _ in
            let symbol = Array(text(at: position))
            position += symbol.count + 1
            return symbol
        }
        return (texts, commonCount)
    }

    private func text(at position: Int) -> Slice<UnsafeBufferPointer<UInt16>> {
        pool[(position + 1)..<(position + 1 + Int(pool[position]))]
    }

    /// Full-width letters and signs are looked up as half-width ones, and capitals as small letters
    package static func normalized(_ unit: UInt16) -> UInt16 {
        switch unit {
        case 0xFF01...0xFF5E: normalized(unit - 0xFEE0)
        case 0x301C: 0x7E  // 〜
        case 0x41...0x5A: unit + 0x20
        default: unit
        }
    }

    /// The sections of a file for symbols in order of preference, with the rare ones last
    package static func encode(_ symbols: [(reading: String, text: String, isRare: Bool)]) -> (starts: [UInt32], pool: [UInt16]) {
        var texts: [[UInt16]: [[UInt16]]] = [:]
        var commonCounts: [[UInt16]: Int] = [:]
        for symbol in symbols {
            let key = symbol.reading.utf16.map(normalized)
            let text = Array(symbol.text.utf16)
            if texts[key]?.contains(text) == true { continue }
            texts[key, default: []].append(text)
            if !symbol.isRare { commonCounts[key, default: 0] += 1 }
        }
        var starts: [UInt32] = []
        var pool: [UInt16] = []
        for key in texts.keys.sorted(by: { $0.lexicographicallyPrecedes($1) }) {
            starts.append(UInt32(pool.count))
            pool += [UInt16(key.count)] + key + [UInt16(texts[key]!.count), UInt16(commonCounts[key] ?? 0)]
            for text in texts[key]! { pool += [UInt16(text.count)] + text }
        }
        return (starts, pool)
    }
}
