/// A word the user registered
public struct UserWord: Hashable, Sendable {
    public enum Kind: Sendable {
        /// A noun, used anywhere in a sentence
        case noun
        /// A short form of a longer text, such as an address. Offered only when it is the whole reading
        case shortcut
    }

    /// In hiragana
    public var reading: String
    public var text: String
    public var kind: Kind

    public init(reading: String, text: String, kind: Kind = .noun) {
        self.reading = reading
        self.text = text
        self.kind = kind
    }
}

/// The words the user registered, arranged for looking them up together with the dictionary. Kept in memory.
struct UserDictionary {
    /// The same as in Mozc's user dictionary, about as cheap as a common word. Cheaper, the words push out others they sound
    /// like. Dearer, they lose to common words (see Evaluation/user-sentences.tsv)
    static let nounCost: Int32 = 2_500

    static let root: Int32 = 0

    /// The text of each noun
    private(set) var nouns: [[UInt16]] = []
    private var shortcuts: [[UInt16]: [[UInt16]]] = [:]
    /// The trie of the nouns: (node, character) → node
    private var children: [UInt64: Int32] = [:]
    private var nounsAtNode: [[Int32]] = [[]]

    init(_ words: [UserWord] = []) {
        for word in Set(words).sorted(by: { ($0.reading, $0.text) < ($1.reading, $1.text) }) {
            let reading = Array(word.reading.utf16)
            let text = Array(word.text.utf16)
            guard !reading.isEmpty, !text.isEmpty else { continue }
            switch word.kind {
            case .shortcut:
                shortcuts[reading, default: []].append(text)
            case .noun:
                var node = Self.root
                for unit in reading {
                    let key = Self.key(node, unit)
                    if children[key] == nil {
                        children[key] = Int32(nounsAtNode.count)
                        nounsAtNode.append([])
                    }
                    node = children[key]!
                }
                nounsAtNode[Int(node)].append(Int32(nouns.count))
                nouns.append(text)
            }
        }
    }

    private static func key(_ node: Int32, _ unit: UInt16) -> UInt64 { UInt64(node) << 16 | UInt64(unit) }

    func child(of node: Int32, unit: UInt16) -> Int32? { children[Self.key(node, unit)] }
    func nouns(at node: Int32) -> [Int32] { nounsAtNode[Int(node)] }
    func shortcuts(for reading: [UInt16]) -> [[UInt16]] { shortcuts[reading] ?? [] }
}
