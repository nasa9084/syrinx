/// A word the user registered
public struct UserWord: Hashable, Sendable {
    /// The part of speech: what the word goes well with, and how it inflects
    public enum Kind: String, CaseIterable, Sendable {
        /// A noun, used anywhere in a sentence. Also takes する
        case noun
        /// A family or given name, which さん and the like follow
        case personName
        case placeName
        /// A verb such as 書く or ググる (ググらない), in the dictionary form
        case godanVerb
        /// A verb such as 食べる or 萌える (萌えない), in the dictionary form
        case ichidanVerb
        /// An adjective that ends with い, such as エモい, in the dictionary form
        case adjective
        /// A short form of a longer text, such as an address. Offered only when it is the whole reading
        case shortcut
        /// Not a word to add: a word never to offer, alone or in a sentence. Each form of a verb is a word of its own.
        /// The reading itself in hiragana or katakana stays, or it could not be typed
        case suppressed
    }

    /// In hiragana
    public var reading: String
    public var text: String
    /// A verb or an adjective that does not end as one in both the reading and the text is used as a noun
    public var kind: Kind

    public init(reading: String, text: String, kind: Kind = .noun) {
        self.reading = reading
        self.text = text
        self.kind = kind
    }
}

/// The words the user registered, arranged for looking them up together with the dictionary. Kept in memory.
struct UserDictionary {
    /// A word in one of its forms
    struct Entry {
        var text: [UInt16]
        var pos: UInt16
        var cost: Int32
    }

    static let root: Int32 = 0

    private(set) var entries: [Entry] = []
    private var shortcuts: [[UInt16]: [[UInt16]]] = [:]
    /// The texts not to offer for each reading
    private var suppressed: [[UInt16]: Set<[UInt16]>] = [:]
    /// The trie of the readings of the entries: (node, character) → node
    private var children: [UInt64: Int32] = [:]
    private var entriesAtNode: [[Int32]] = [[]]

    init(_ words: [UserWord] = [], forms: [UserForm] = []) {
        let forms = Dictionary(grouping: forms, by: \.kind)
        for word in Set(words).sorted(by: { ($0.reading, $0.text, $0.kind.rawValue) < ($1.reading, $1.text, $1.kind.rawValue) }) {
            let reading = Array(word.reading.utf16)
            let text = Array(word.text.utf16)
            guard !reading.isEmpty, !text.isEmpty else { continue }
            if word.kind == .suppressed {
                // Without the word in hiragana there would be no way to write a sentence with it
                if text != reading { suppressed[reading, default: []].insert(text) }
                continue
            }
            guard let kind = UserWordKind(word.kind) else {
                shortcuts[reading, default: []].append(text)
                continue
            }
            let inflected = (forms[kind] ?? []).filter { form in
                form.ending == 0 || (reading.count > 1 && reading.last == form.ending && text.last == form.ending)
            }
            for form in inflected.isEmpty ? forms[.noun] ?? [] : inflected {
                let dropped = form.ending == 0 ? 0 : 1
                add(
                    reading: reading.dropLast(dropped) + form.suffix,
                    Entry(text: text.dropLast(dropped) + form.suffix, pos: form.pos, cost: Self.cost(of: form.kind)))
            }
        }
    }

    /// About as cheap as a common word. Cheaper, the words push out others they sound like. Dearer, they lose to common words
    /// (see Evaluation/user-sentences.tsv). Names connect less cheaply than nouns, so they need less of their own
    private static func cost(of kind: UserWordKind) -> Int32 { kind == .personName ? 1_000 : 2_500 }

    private mutating func add(reading: [UInt16], _ entry: Entry) {
        var node = Self.root
        for unit in reading {
            let key = Self.key(node, unit)
            if children[key] == nil {
                children[key] = Int32(entriesAtNode.count)
                entriesAtNode.append([])
            }
            node = children[key]!
        }
        entriesAtNode[Int(node)].append(Int32(entries.count))
        entries.append(entry)
    }

    private static func key(_ node: Int32, _ unit: UInt16) -> UInt64 { UInt64(node) << 16 | UInt64(unit) }

    func child(of node: Int32, unit: UInt16) -> Int32? { children[Self.key(node, unit)] }
    func entries(at node: Int32) -> [Int32] { entriesAtNode[Int(node)] }
    func entries(for reading: [UInt16]) -> [Int32] {
        var node = Self.root
        for unit in reading {
            guard let next = child(of: node, unit: unit) else { return [] }
            node = next
        }
        return entries(at: node)
    }
    func shortcuts(for reading: [UInt16]) -> [[UInt16]] { shortcuts[reading] ?? [] }

    var suppressesWords: Bool { !suppressed.isEmpty }
    func suppresses(_ text: [UInt16], for reading: [UInt16]) -> Bool { suppressed[reading]?.contains(text) ?? false }
    /// Whether a sentence seems to have a suppressed word in it. For sentences whose words are not known
    func suppressesPart(of text: [UInt16], for reading: [UInt16]) -> Bool {
        suppressed.contains { word in
            reading.contains(word.key) && word.value.contains { text.contains($0) }
        }
    }
}

extension UserWordKind {
    /// nil for a shortcut or a suppressed word, which are no parts of a sentence
    init?(_ kind: UserWord.Kind) {
        switch kind {
        case .noun: self = .noun
        case .personName: self = .personName
        case .placeName: self = .placeName
        case .godanVerb: self = .godanVerb
        case .ichidanVerb: self = .ichidanVerb
        case .adjective: self = .adjective
        case .shortcut, .suppressed: return nil
        }
    }
}
