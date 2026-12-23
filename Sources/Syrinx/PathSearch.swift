/// A way to write the whole reading
struct Path {
    /// Indexes of the words in the lattice, in order
    var nodes: [Int]
    var text: [UInt16]
    var cost: Int32
}

extension Lattice {
    // MARK: - The cheapest paths

    /// The cheapest ways to write the reading, each text once, cheapest first.
    ///
    /// Searches from the end of the text. The cost still ahead is known exactly from the columns (`pathCost`), so paths come
    /// out in order (A*).
    func paths(limit: Int) -> [Path] {
        guard !reading.isEmpty, limit > 0 else { return [] }
        struct Step {
            var node: Int32
            /// The step after this one in the text
            var next: Int32
            /// The cost of everything after this word
            var costAfter: Int32
        }
        var steps: [Step] = []
        var queue = PriorityQueue()
        for index in nodes(endingAt: reading.count) {
            let costAfter = endCost(right: nodes[index].right)
            queue.push(cost: nodes[index].pathCost + costAfter, value: Int32(steps.count))
            steps.append(Step(node: Int32(index), next: -1, costAfter: costAfter))
        }

        var found: [Path] = []
        var texts = Set<[UInt16]>()
        // The same text comes up again with other parts of speech. Give up rather than go through them all
        var budget = 200_000
        while found.count < limit, budget > 0, let (cost, value) = queue.pop() {
            let step = steps[Int(value)]
            let node = nodes[Int(step.node)]
            if node.start == 0 {
                var path = Path(nodes: [], text: [], cost: cost)
                var current = value
                while current >= 0 {
                    let index = Int(steps[Int(current)].node)
                    path.nodes.append(index)
                    appendText(of: nodes[index], to: &path.text)
                    current = steps[Int(current)].next
                }
                if texts.insert(path.text).inserted { found.append(path) }
                continue
            }
            let start = Int(node.start)
            for index in nodes(endingAt: start) {
                let previous = nodes[index]
                let costAfter =
                    step.costAfter + node.wordCost
                    + transitionCost(right: previous.right, left: node.left, position: start)
                queue.push(cost: previous.pathCost + costAfter, value: Int32(steps.count))
                steps.append(Step(node: Int32(index), next: value, costAfter: costAfter))
                budget -= 1
            }
        }
        return found
    }

    // MARK: - The cheapest path with a given beginning

    /// The cheapest way to write the reading so that the text begins with `prefix`, or nil if there is none.
    ///
    /// For converting together with a language model: the model fixes the text as far as it is sure, and the dictionary
    /// writes the rest.
    func path(beginningWith prefix: [UInt16]) -> Path? {
        guard !reading.isEmpty else { return nil }
        struct State {
            var node: Int32
            var right: UInt16
            /// How much of the prefix the text matches up to here
            var matched: Int32
            var cost: Int32
            var previous: Int32
        }
        var states = [State(node: -1, right: 0, matched: 0, cost: 0, previous: -1)]
        /// The states at each position
        var positions: [[Int32]] = [[0]]
        var text: [UInt16] = []
        for end in 1...reading.count {
            var best: [UInt64: State] = [:]
            for index in nodes(endingAt: end) {
                let node = nodes[index]
                let start = Int(node.start)
                guard !positions[start].isEmpty else { continue }
                text.removeAll(keepingCapacity: true)
                appendText(of: node, to: &text)
                for stateIndex in positions[start] {
                    let state = states[Int(stateIndex)]
                    let matched = Int(state.matched)
                    let compared = min(prefix.count - matched, text.count)
                    guard (0..<compared).allSatisfy({ prefix[matched + $0] == text[$0] }) else { continue }
                    let cost =
                        state.cost + node.wordCost + transitionCost(right: state.right, left: node.left, position: start)
                    let key = UInt64(matched + compared) << 16 | UInt64(node.right)
                    if let other = best[key], other.cost <= cost { continue }
                    best[key] = State(
                        node: Int32(index), right: node.right, matched: Int32(matched + compared), cost: cost,
                        previous: stateIndex)
                }
            }
            positions.append(best.values.map { state in
                states.append(state)
                return Int32(states.count - 1)
            })
        }
        let last = positions[reading.count].lazy
            .filter { states[Int($0)].matched == prefix.count }
            .map { (index: $0, cost: states[Int($0)].cost + endCost(right: states[Int($0)].right)) }
            .min { $0.cost < $1.cost }
        guard let last else { return nil }
        var path = Path(nodes: [], text: [], cost: last.cost)
        var current = last.index
        while current > 0 {
            path.nodes.append(Int(states[Int(current)].node))
            current = states[Int(current)].previous
        }
        path.nodes.reverse()
        for index in path.nodes { appendText(of: nodes[index], to: &path.text) }
        return path
    }
}

/// A binary heap that gives the lowest cost first
struct PriorityQueue {
    private var items: [(cost: Int32, value: Int32)] = []

    mutating func push(cost: Int32, value: Int32) {
        items.append((cost, value))
        var index = items.count - 1
        while index > 0 {
            let parent = (index - 1) / 2
            guard items[index].cost < items[parent].cost else { break }
            items.swapAt(index, parent)
            index = parent
        }
    }

    mutating func pop() -> (cost: Int32, value: Int32)? {
        guard let first = items.first else { return nil }
        let last = items.removeLast()
        guard !items.isEmpty else { return first }
        items[0] = last
        var index = 0
        while true {
            var smallest = index
            for child in [2 * index + 1, 2 * index + 2]
            where child < items.count && items[child].cost < items[smallest].cost { smallest = child }
            guard smallest != index else { break }
            items.swapAt(index, smallest)
            index = smallest
        }
        return first
    }
}
