/// One form of a kind of word the user registers: its part of speech, and how its ending changes
package struct UserForm: Hashable, Sendable {
    package var kind: UserWordKind
    /// The character the word ends with in the dictionary form, which `suffix` replaces. 0 when the word does not inflect
    package var ending: UInt16
    package var pos: UInt16
    package var suffix: [UInt16]

    package init(kind: UserWordKind, ending: UInt16, pos: UInt16, suffix: [UInt16]) {
        self.kind = kind
        self.ending = ending
        self.pos = pos
        self.suffix = suffix
    }

    package var encoded: [UInt16] { [kind.rawValue, ending, pos, UInt16(suffix.count)] + suffix }

    static func read(_ units: UnsafeBufferPointer<UInt16>) throws -> [UserForm] {
        var forms: [UserForm] = []
        var index = 0
        while index < units.count {
            guard index + 4 <= units.count, let kind = UserWordKind(rawValue: units[index]) else {
                throw ConversionDictionary.LoadError.truncated
            }
            let start = index + 4
            let end = start + Int(units[index + 3])
            guard end <= units.count else { throw ConversionDictionary.LoadError.truncated }
            forms.append(UserForm(kind: kind, ending: units[index + 1], pos: units[index + 2], suffix: Array(units[start..<end])))
            index = end
        }
        return forms
    }
}
