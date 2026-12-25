// SPDX-License-Identifier: MPL-2.0

import Compression
import Foundation

/// Reads a ZIP (or CBZ) file one entry at a time, straight from the central directory at its end,
/// so opening a chapter never unpacks the pages that are not shown. Never writes to the file.
///
/// Stored and deflated entries are read. Encrypted, ZIP64 and split archives are refused with an
/// error of their own, and every size in the file is checked against the file itself, so a damaged
/// or hostile archive fails instead of reading out of bounds or filling the storage.
public struct ZipArchive: Sendable {
    public enum Failure: Error, Equatable {
        /// Not a ZIP file, or cut short.
        case notAnArchive
        case encrypted
        /// ZIP64, split across files, or a compression method other than stored and deflate.
        case unsupported
        /// The contents do not match what the archive says about them.
        case damaged
    }

    public struct Entry: Hashable, Sendable {
        public let path: String
        public let size: Int
        let compressedSize: Int
        let checksum: UInt32
        let method: UInt16
        let flags: UInt16
        let headerOffset: Int

        /// Why this entry cannot be unpacked, as far as the archive's own list tells.
        var obstacle: Failure? {
            if flags & 0x2041 != 0 { return .encrypted }
            guard method == 0 || method == 8, size != 0xffff_ffff, compressedSize != 0xffff_ffff,
                  headerOffset != 0xffff_ffff else { return .unsupported }
            return size > ZipArchive.maxEntrySize ? .damaged : nil
        }
    }

    /// The largest entry unpacked, the same as the host's limit for a downloaded image. A page is a
    /// few megabytes, a long strip some tens; this only stops an archive built to fill the storage.
    static let maxEntrySize = 128 * 1024 * 1024
    private static let maxDirectorySize = 64 * 1024 * 1024

    public let url: URL
    /// The files (not folders) in the order the archive lists them.
    public let entries: [Entry]

    public init(url: URL) throws {
        self.url = url
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let length = Int(try handle.seekToEnd())

        // The end record is 22 bytes plus a comment of up to 65,535.
        let tailLength = min(length, 22 + 65_535)
        guard tailLength >= 22 else { throw Failure.notAnArchive }
        let tail = try Self.read(handle, at: length - tailLength, count: tailLength)
        guard let end = stride(from: tailLength - 22, through: 0, by: -1).first(where: {
            tail.uint32($0) == 0x0605_4b50 && $0 + 22 + Int(tail.uint16($0 + 20)) <= tailLength
        }) else { throw Failure.notAnArchive }

        let count = Int(tail.uint16(end + 10))
        let directorySize = Int(tail.uint32(end + 12))
        let directoryOffset = Int(tail.uint32(end + 16))
        guard tail.uint16(end + 4) == 0, tail.uint16(end + 6) == 0, tail.uint16(end + 8) == tail.uint16(end + 10),
              count != 0xffff, directorySize != 0xffff_ffff, directoryOffset != 0xffff_ffff
        else { throw Failure.unsupported }
        guard directorySize <= Self.maxDirectorySize,
              directoryOffset + directorySize <= length - tailLength + end else { throw Failure.damaged }

        let directory = try Self.read(handle, at: directoryOffset, count: directorySize)
        var entries: [Entry] = []
        var at = 0
        for _ in 0..<count {
            guard at + 46 <= directory.count, directory.uint32(at) == 0x0201_4b50 else { throw Failure.damaged }
            let nameLength = Int(directory.uint16(at + 28))
            let next = at + 46 + nameLength + Int(directory.uint16(at + 30)) + Int(directory.uint16(at + 32))
            guard next <= directory.count else { throw Failure.damaged }
            let flags = directory.uint16(at + 8)
            let name = directory[(at + 46)..<(at + 46 + nameLength)]
            // Windows tools may write "\" between folders.
            let path = Self.text(name, isUTF8: flags & 0x800 != 0).replacingOccurrences(of: "\\", with: "/")
            if !path.hasSuffix("/") {
                entries.append(Entry(path: path, size: Int(directory.uint32(at + 24)),
                                     compressedSize: Int(directory.uint32(at + 20)),
                                     checksum: directory.uint32(at + 16), method: directory.uint16(at + 10),
                                     flags: flags, headerOffset: Int(directory.uint32(at + 42))))
            }
            at = next
        }
        self.entries = entries
    }

    /// Unpacks one entry to `destination`, replacing a file already there. Nothing is left behind
    /// when it fails.
    public func extract(_ entry: Entry, to destination: URL) throws {
        if let obstacle = entry.obstacle { throw obstacle }

        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        let length = Int(try input.seekToEnd())
        guard entry.headerOffset + 30 <= length else { throw Failure.damaged }
        let header = try Self.read(input, at: entry.headerOffset, count: 30)
        guard header.uint32(0) == 0x0403_4b50 else { throw Failure.damaged }
        let start = entry.headerOffset + 30 + Int(header.uint16(26)) + Int(header.uint16(28))
        guard start + entry.compressedSize <= length else { throw Failure.damaged }
        try input.seek(toOffset: UInt64(start))

        try Data().write(to: destination)
        do {
            let output = try FileHandle(forWritingTo: destination)
            defer { try? output.close() }
            var written = 0
            var checksum = CRC32()
            func write(_ chunk: Data) throws {
                written += chunk.count
                guard written <= entry.size else { throw Failure.damaged }
                checksum.update(chunk)
                try output.write(contentsOf: chunk)
            }

            var filter: OutputFilter?
            if entry.method == 8 {
                filter = try OutputFilter(.decompress, using: .zlib) { chunk in
                    if let chunk { try write(chunk) }
                }
            }
            var left = entry.compressedSize
            while left > 0 {
                try Task.checkCancellation()
                try autoreleasepool {
                    guard let chunk = try input.read(upToCount: min(left, 256 * 1024)), !chunk.isEmpty
                    else { throw Failure.damaged }
                    left -= chunk.count
                    if let filter { try filter.write(chunk) } else { try write(chunk) }
                }
            }
            try filter?.finalize()
            guard written == entry.size, checksum.value == entry.checksum else { throw Failure.damaged }
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error is FilterError ? Failure.damaged : error
        }
    }

    private static func read(_ handle: FileHandle, at offset: Int, count: Int) throws -> [UInt8] {
        guard count > 0 else { return [] }
        try handle.seek(toOffset: UInt64(offset))
        guard let data = try handle.read(upToCount: count), data.count == count else { throw Failure.notAnArchive }
        return [UInt8](data)
    }

    /// Names without the UTF-8 flag are in whatever encoding the tool used. Many write UTF-8 anyway;
    /// older Japanese tools write Shift JIS. A wrong guess only affects a name nobody sees.
    private static func text(_ bytes: ArraySlice<UInt8>, isUTF8: Bool) -> String {
        if let text = String(bytes: bytes, encoding: .utf8) { return text }
        if !isUTF8, let text = String(bytes: bytes, encoding: .shiftJIS) { return text }
        return String(decoding: bytes, as: UTF8.self)
    }
}

private extension [UInt8] {
    func uint16(_ at: Int) -> UInt16 { UInt16(self[at]) | UInt16(self[at + 1]) << 8 }
    func uint32(_ at: Int) -> UInt32 { UInt32(uint16(at)) | UInt32(uint16(at + 2)) << 16 }
}

/// The checksum ZIP files carry for each entry.
struct CRC32 {
    private static let table: [UInt32] = (0..<256).map { byte in
        (0..<8).reduce(UInt32(byte)) { value, _ in value & 1 == 1 ? 0xedb8_8320 ^ (value >> 1) : value >> 1 }
    }
    private var state: UInt32 = 0xffff_ffff
    var value: UInt32 { ~state }

    mutating func update(_ data: Data) {
        var state = state
        Self.table.withUnsafeBufferPointer { table in
            data.withUnsafeBytes { bytes in
                for byte in bytes { state = table[Int(UInt8(truncatingIfNeeded: state) ^ byte)] ^ (state >> 8) }
            }
        }
        self.state = state
    }
}
