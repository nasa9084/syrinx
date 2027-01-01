/// UTF-16 units that are looked up so often that hashing them takes longer than all the rest
struct UnitSet {
    private var bits = [UInt64](repeating: 0, count: 1 << 10)

    init(_ units: some Sequence<UInt16>) {
        for unit in units { bits[Int(unit >> 6)] |= 1 << UInt64(unit & 63) }
    }

    func contains(_ unit: UInt16) -> Bool { bits[Int(unit >> 6)] >> UInt64(unit & 63) & 1 == 1 }
}
