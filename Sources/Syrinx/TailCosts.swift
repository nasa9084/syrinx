/// What it costs to write the rest of a reading from each position on, to compare many readings that end alike
struct TailCosts {
    private let lattice: Lattice
    /// The indexes of the words in the lattice that start at each position
    private var starting: [[Int32]]
    /// For each position, what is known after words with each right id
    private var known: [[(right: UInt16, cost: Int32, next: Int32)]]

    init(of lattice: Lattice) {
        self.lattice = lattice
        starting = Array(repeating: [], count: lattice.reading.count + 1)
        known = Array(repeating: [], count: lattice.reading.count + 1)
        for (index, node) in lattice.nodes.enumerated() { starting[Int(node.start)].append(Int32(index)) }
    }

    /// The cost of the cheapest path from a position to the end, after a word with the right id
    mutating func cost(from position: Int, right: UInt16) -> Int32 {
        if position == lattice.reading.count { return lattice.endCost(right: right) }
        if let tail = known[position].first(where: { $0.right == right }) { return tail.cost }
        var least = Int32.max / 2
        var next: Int32 = -1
        for index in starting[position] {
            let node = lattice.nodes[Int(index)]
            let before = lattice.dictionary.connectionCost(right: right, left: node.left) + node.wordCost
            guard before < least else { continue }
            let cost = before + cost(from: Int(node.end), right: node.right)
            if cost < least { (least, next) = (cost, index) }
        }
        known[position].append((right, least, next))
        return least
    }

    /// The words of the cheapest path through a word, or nil if it is dearer than `limit`
    mutating func path(through index: Int, limit: Int32) -> [Int]? {
        let node = lattice.nodes[index]
        guard node.pathCost < limit, node.pathCost + cost(from: Int(node.end), right: node.right) < limit else { return nil }
        var path = [index]
        while case let previous = Int(lattice.nodes[path[path.count - 1]].previous), previous >= 0 { path.append(previous) }
        path.reverse()
        while case let last = lattice.nodes[path[path.count - 1]], Int(last.end) < lattice.reading.count {
            _ = cost(from: Int(last.end), right: last.right)
            path.append(Int(known[Int(last.end)].first { $0.right == last.right }!.next))
        }
        return path
    }

    /// The cost of the cheapest path through another reading, which `other` is left at the beginning of.
    /// Words of the user's history that go together are not looked at after the place where the readings become the same
    mutating func leastCost(of reading: [UInt16], in other: inout Lattice) -> Int32 {
        let old = lattice.reading
        var same = 0
        while same < min(old.count, reading.count) - 1, old[old.count - 1 - same] == reading[reading.count - 1 - same] { same += 1 }
        let start = reading.count - same
        let shift = old.count - reading.count
        var end = start
        other.setReading(Array(reading[..<end]))
        while end < reading.count, other.earliestUnfinished < start {
            end += 1
            other.setReading(Array(reading[..<end]))
        }
        var least = Int32.max / 2
        for position in start...end {
            for index in other.nodes(endingAt: position) {
                let node = other.nodes[index]
                guard node.start < start, node.pathCost < least else { continue }
                least = min(least, node.pathCost + cost(from: position + shift, right: node.right))
            }
        }
        return least
    }
}
