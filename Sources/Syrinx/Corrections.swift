/// Marks that are easily left out or taken for each other while typing: dakuten, handakuten, and the size of small kana.
/// Hardly anyone adds one by mistake, so none is ever taken away (は for ば)
enum Corrections {
    /// How many characters of one word may differ from the ones typed
    static let limit: Int32 = 2
    /// The cost of each. The lower, the more is corrected, and the more often what was typed on purpose is too
    static let cost: Int32 = 1_500
    /// How much cheaper than the reading as it was typed a correction must be to come ahead of it
    static let leadingGain: Int32 = 1_500
    /// How much cheaper it must be for the ways to write the reading as it was typed to be left out
    static let certainGain: Int32 = 3_500

    /// What a character may stand for with its mark left out (か for が, は for ば and ぱ, つ for づ and っ) or another one put on
    /// (ば for ぱ, づ for っ)
    static func marked(_ unit: UInt16) -> [UInt16] { table[unit] ?? [] }

    private static let table: [UInt16: [UInt16]] = {
        var table: [UInt16: [UInt16]] = [:]
        // The small one comes right before, the one with dakuten right after, and the one with handakuten after that
        for unit in "かきくけこさしすせそたちつてとはひふへほ".utf16 { table[unit] = [unit + 1] }
        for unit in "はひふへほ".utf16 { table[unit]?.append(unit + 2) }
        for unit in "つやゆよあいうえお".utf16 { table[unit, default: []].append(unit - 1) }
        // The key that goes through them pressed once too often or too few times
        for unit in "ばびぶべぼ".utf16 { table[unit] = [unit + 1] }
        for unit in "ぱぴぷぺぽ".utf16 { table[unit] = [unit - 1] }
        for (small, voiced) in zip("っ".utf16, "づ".utf16) { (table[small], table[voiced]) = ([voiced], [small]) }
        return table
    }()
}
