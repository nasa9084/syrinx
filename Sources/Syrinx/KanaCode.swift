/// One-byte codes for the characters a reading in the dictionary may contain.
///
/// 0 is reserved for "not in any reading". Other characters still pass through the converter as they are.
package enum KanaCode {
    package static func encode(_ unit: UInt16) -> UInt8 {
        switch unit {
        case 0x3041...0x3096: UInt8(unit - 0x3041 + 1)  // ぁ...ゖ: 1...86
        case 0x30FC: 87  // ー
        case 0x30FB: 88  // ・
        case 0x3001: 89  // 、
        case 0x3002: 90  // 。
        case 0x300C: 91  // 「
        case 0x300D: 92  // 」
        case 0x301C, 0xFF5E: 93  // 〜 ～
        case 0x21...0x7E: UInt8(unit - 0x21 + 100)  // 100...193
        default: 0
        }
    }

    /// The character of a code. 0 for a code of none
    package static func decode(_ code: UInt8) -> UInt16 {
        switch code {
        case 1...86: UInt16(code) + 0x3041 - 1
        case 87: 0x30FC
        case 88: 0x30FB
        case 89: 0x3001
        case 90: 0x3002
        case 91: 0x300C
        case 92: 0x300D
        case 93: 0x301C
        case 100...193: UInt16(code) - 100 + 0x21
        default: 0
        }
    }

    /// The codes for a whole reading, or nil if a character has no code
    package static func encode(_ reading: String) -> [UInt8]? {
        var codes: [UInt8] = []
        codes.reserveCapacity(reading.utf16.count)
        for unit in reading.utf16 {
            let code = encode(unit)
            if code == 0 { return nil }
            codes.append(code)
        }
        return codes
    }
}

package func katakana(_ unit: UInt16) -> UInt16 {
    (0x3041...0x3096).contains(unit) ? unit + 0x60 : unit
}

extension String {
    package var toKatakana: String { String(decoding: utf16.map(katakana), as: UTF16.self) }
}
