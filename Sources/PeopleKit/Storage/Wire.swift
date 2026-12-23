import CPeopleZlib
import Foundation

/// How values are written to disk and inside encrypted objects.
enum Wire {
    static func encode(_ value: some Encodable) throws -> Data {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return try encoder.encode(value)
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        try PropertyListDecoder().decode(type, from: data)
    }

    enum CompressionError: Error { case failed(Int32), tooLarge }

    /// The original size as four bytes, then a zlib stream.
    static func compress(_ data: Data) throws -> Data {
        var size = compressBound(uLong(data.count))
        var output = Data(count: Int(size))
        let status = output.withUnsafeMutableBytes { target in
            data.withUnsafeBytes { source in
                compress2(target.bindMemory(to: Bytef.self).baseAddress, &size,
                          source.bindMemory(to: Bytef.self).baseAddress, uLong(data.count), 6)
            }
        }
        guard status == Z_OK else { throw CompressionError.failed(status) }
        return UInt32(data.count).bytes + output.prefix(Int(size))
    }

    static func decompress(_ data: Data, limit: Int = 256_000_000) throws -> Data {
        let data = Data(data)
        guard data.count >= 4 else { throw CompressionError.tooLarge }
        let expected = Int(UInt32(bytes: data.prefix(4)))
        guard expected <= limit else { throw CompressionError.tooLarge }
        var size = uLong(expected)
        var output = Data(count: max(expected, 1))
        let status = output.withUnsafeMutableBytes { target in
            data.dropFirst(4).withUnsafeBytes { source in
                uncompress(target.bindMemory(to: Bytef.self).baseAddress, &size,
                           source.bindMemory(to: Bytef.self).baseAddress, uLong(source.count))
            }
        }
        guard status == Z_OK, Int(size) == expected else { throw CompressionError.failed(status) }
        return output.prefix(expected)
    }
}

extension UInt32 {
    var bytes: Data { withUnsafeBytes(of: bigEndian) { Data($0) } }
    init(bytes: some Collection<UInt8>) { self = bytes.reduce(0) { $0 << 8 | UInt32($1) } }
}
