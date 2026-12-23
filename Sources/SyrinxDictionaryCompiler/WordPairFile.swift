import Foundation

/// The file syrinx-train writes: the keys of the features, ascending (UInt32, little endian), then a weight for each (Int8)
public enum WordPairFile {
    public enum ReadError: Error { case malformed }

    public static func write(_ pairs: [(key: UInt32, weight: Int8)]) -> Data {
        let sorted = pairs.sorted { $0.key < $1.key }
        var data = Data()
        for pair in sorted { withUnsafeBytes(of: pair.key.littleEndian) { data.append(contentsOf: $0) } }
        for pair in sorted { data.append(UInt8(bitPattern: pair.weight)) }
        return data
    }

    public static func read(_ data: Data) throws -> [(key: UInt32, weight: Int8)] {
        guard data.count % 5 == 0 else { throw ReadError.malformed }
        let count = data.count / 5
        let bytes = [UInt8](data)
        return (0..<count).map { index in
            let key = (0..<4).reduce(UInt32(0)) { $0 | UInt32(bytes[index * 4 + $1]) << UInt32($1 * 8) }
            return (key, Int8(bitPattern: bytes[count * 4 + index]))
        }
    }
}
