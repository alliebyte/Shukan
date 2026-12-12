// SPDX-License-Identifier: MPL-2.0

import Compression
import Foundation

/// Reads Protocol Buffers' wire format: just enough for a repository index, so no library is
/// needed. Unknown fields are skipped, as protobuf intends.
struct ProtoReader {
    enum Value {
        case varint(UInt64)
        case bytes(ArraySlice<UInt8>)
        /// A fixed 32- or 64-bit value; the index has none, so it is skipped.
        case fixed
    }

    struct Malformed: Error {}

    private let bytes: ArraySlice<UInt8>
    private var position: Int

    init(_ bytes: ArraySlice<UInt8>) {
        self.bytes = bytes
        self.position = bytes.startIndex
    }

    /// The next field, or nil at the end.
    mutating func next() throws(Malformed) -> (field: Int, value: Value)? {
        guard position < bytes.endIndex else { return nil }
        let key = try varint()
        let field = Int(key >> 3)
        guard field > 0 else { throw Malformed() }
        switch key & 7 {
        case 0:
            return (field, .varint(try varint()))
        case 1:
            try skip(8)
            return (field, .fixed)
        case 2:
            let length = try varint()
            guard length <= UInt64(bytes.endIndex - position) else { throw Malformed() }
            let start = position
            position += Int(length)
            return (field, .bytes(bytes[start..<position]))
        case 5:
            try skip(4)
            return (field, .fixed)
        default:
            throw Malformed()   // groups (3, 4) are not used by the index
        }
    }

    private mutating func varint() throws(Malformed) -> UInt64 {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        while position < bytes.endIndex, shift < 64 {
            let byte = bytes[position]
            position += 1
            result |= UInt64(byte & 0x7f) << shift
            if byte < 0x80 { return result }
            shift += 7
        }
        throw Malformed()
    }

    private mutating func skip(_ count: Int) throws(Malformed) {
        guard bytes.endIndex - position >= count else { throw Malformed() }
        position += count
    }
}

extension ProtoReader.Value {
    var string: String? {
        guard case .bytes(let bytes) = self else { return nil }
        return String(decoding: bytes, as: UTF8.self)
    }

    var message: ProtoReader? {
        guard case .bytes(let bytes) = self else { return nil }
        return ProtoReader(bytes)
    }

    var number: UInt64? {
        guard case .varint(let number) = self else { return nil }
        return number
    }
}

/// gzip files (RFC 1952), unpacked with Apple's Compression framework.
enum Gzip {
    struct Failure: Error {}

    static func isGzip(_ data: Data) -> Bool {
        data.count >= 18 && data[data.startIndex] == 0x1f && data[data.startIndex + 1] == 0x8b
    }

    /// The unpacked contents; fails on a damaged file or one that unpacks to more than `limit` bytes.
    static func decompress(_ data: Data, limit: Int) throws(Failure) -> [UInt8] {
        let bytes = [UInt8](data)
        guard bytes.count >= 18, bytes[0] == 0x1f, bytes[1] == 0x8b, bytes[2] == 8 else { throw Failure() }
        let flags = bytes[3]
        var start = 10
        if flags & 0x04 != 0 {                                   // extra field
            guard start + 2 <= bytes.count else { throw Failure() }
            start += 2 + (Int(bytes[start]) | Int(bytes[start + 1]) << 8)
        }
        for flag in [UInt8(0x08), 0x10] where flags & flag != 0 { // file name, comment
            while start < bytes.count, bytes[start] != 0 { start += 1 }
            start += 1
        }
        if flags & 0x02 != 0 { start += 2 }                      // header checksum
        let end = bytes.count - 8
        guard start < end else { throw Failure() }

        var output: [UInt8] = []
        do {
            let filter = try OutputFilter(.decompress, using: .zlib) { chunk in
                guard let chunk else { return }
                guard output.count + chunk.count <= limit else { throw Failure() }
                output.append(contentsOf: chunk)
            }
            try filter.write(Data(bytes[start..<end]))
            try filter.finalize()
        } catch {
            throw Failure()
        }
        // The trailer ends with the unpacked size modulo 2^32.
        let size = UInt32(bytes[end + 4]) | UInt32(bytes[end + 5]) << 8 | UInt32(bytes[end + 6]) << 16 | UInt32(bytes[end + 7]) << 24
        guard UInt32(truncatingIfNeeded: output.count) == size else { throw Failure() }
        return output
    }
}
