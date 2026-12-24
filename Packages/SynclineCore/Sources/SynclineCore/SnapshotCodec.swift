import Foundation

/// The memory file's format: compact binary, read and written in one pass with no intermediate object tree,
/// so a 200,000-entry memory costs about its own size in RAM (a property list costs ten times more).
///
///     "SYNCLMEM"  UInt32 format  16-byte task UUID  Float64 savedAt  UInt32 count
///     count × { UInt32 pathLength, path UTF-8, UInt8 flags (1 left, 2 right, 4 hash), [entry], [entry], [UInt8 length, hash] }
///     entry = UInt8 kind, Int64 size, Float64 modified, UInt64 fileID, UInt32 linkLength (0xFFFFFFFF: none), link UTF-8
///
/// All numbers little-endian.
enum SnapshotCodec {
    static let magic = Array("SYNCLMEM".utf8)

    enum DecodeError: Error { case notASnapshot, newerFormat(Int), truncated }

    static func encode(_ snapshot: Snapshot) -> Data {
        var out = Data()
        out.reserveCapacity(64 + snapshot.records.count * 80)
        out.append(contentsOf: magic)
        append(UInt32(snapshot.format), to: &out)
        withUnsafeBytes(of: snapshot.taskID.uuid) { out.append(contentsOf: $0) }
        append(snapshot.savedAt.timeIntervalSince1970.bitPattern, to: &out)
        append(UInt32(snapshot.records.count), to: &out)
        for (path, record) in snapshot.records {
            appendString(path, to: &out)
            var flags: UInt8 = 0
            if record.left != nil { flags |= 1 }
            if record.right != nil { flags |= 2 }
            if record.hash != nil { flags |= 4 }
            out.append(flags)
            if let left = record.left { appendEntry(left, to: &out) }
            if let right = record.right { appendEntry(right, to: &out) }
            if let hash = record.hash {
                let bytes = Array(hash.utf8.prefix(255))
                out.append(UInt8(bytes.count))
                out.append(contentsOf: bytes)
            }
        }
        return out
    }

    static func decode(_ data: Data) throws -> Snapshot {
        try data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) -> Snapshot in
            var reader = Reader(buffer: buffer)
            guard buffer.count >= magic.count, Array(buffer.prefix(magic.count)) == magic else { throw DecodeError.notASnapshot }
            reader.offset = magic.count
            let format = Int(try reader.read(UInt32.self))
            guard format <= Snapshot.currentFormat else { throw DecodeError.newerFormat(format) }
            let uuidBytes = try reader.bytes(16)
            let uuid = UUID(uuid: (uuidBytes[0], uuidBytes[1], uuidBytes[2], uuidBytes[3], uuidBytes[4], uuidBytes[5], uuidBytes[6], uuidBytes[7],
                                   uuidBytes[8], uuidBytes[9], uuidBytes[10], uuidBytes[11], uuidBytes[12], uuidBytes[13], uuidBytes[14], uuidBytes[15]))
            let savedAt = Date(timeIntervalSince1970: Double(bitPattern: try reader.read(UInt64.self)))
            let count = Int(try reader.read(UInt32.self))
            var records: [String: BaseRecord] = [:]
            // The count is only a claim: a damaged file mustn't reserve gigabytes.
            records.reserveCapacity(min(count, buffer.count / 8))
            for _ in 0..<count {
                let path = try reader.string()
                let flags = try reader.read(UInt8.self)
                let left = flags & 1 != 0 ? try reader.entry() : nil
                let right = flags & 2 != 0 ? try reader.entry() : nil
                var hash: String?
                if flags & 4 != 0 {
                    let length = Int(try reader.read(UInt8.self))
                    hash = String(decoding: try reader.bytes(length), as: UTF8.self)
                }
                records[path] = BaseRecord(left: left, right: right, hash: hash)
            }
            var snapshot = Snapshot(taskID: uuid, savedAt: savedAt, records: records)
            snapshot.format = format
            return snapshot
        }
    }

    private static func append<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }

    private static func appendString(_ string: String, to data: inout Data) {
        var string = string
        string.withUTF8 { bytes in
            append(UInt32(bytes.count), to: &data)
            data.append(contentsOf: bytes)
        }
    }

    private static func appendEntry(_ entry: FileEntry, to data: inout Data) {
        data.append(entry.kind.rawValue)
        append(UInt64(bitPattern: entry.size), to: &data)
        append(entry.modified.bitPattern, to: &data)
        append(entry.fileID, to: &data)
        if let link = entry.linkTarget { appendString(link, to: &data) } else { append(UInt32.max, to: &data) }
    }

    struct Reader {
        let buffer: UnsafeRawBufferPointer
        var offset = 0

        mutating func read<T: FixedWidthInteger>(_: T.Type) throws -> T {
            let size = MemoryLayout<T>.size
            guard offset + size <= buffer.count else { throw DecodeError.truncated }
            var value: T = 0
            withUnsafeMutableBytes(of: &value) { $0.copyMemory(from: UnsafeRawBufferPointer(rebasing: buffer[offset..<offset + size])) }
            offset += size
            return T(littleEndian: value)
        }

        mutating func bytes(_ count: Int) throws -> UnsafeRawBufferPointer {
            guard count >= 0, offset + count <= buffer.count else { throw DecodeError.truncated }
            defer { offset += count }
            return UnsafeRawBufferPointer(rebasing: buffer[offset..<offset + count])
        }

        mutating func string() throws -> String {
            let length = Int(try read(UInt32.self))
            return String(decoding: try bytes(length), as: UTF8.self)
        }

        mutating func entry() throws -> FileEntry {
            guard let kind = EntryKind(rawValue: try read(UInt8.self)) else { throw DecodeError.truncated }
            let size = Int64(bitPattern: try read(UInt64.self))
            let modified = Double(bitPattern: try read(UInt64.self))
            let fileID = try read(UInt64.self)
            let linkLength = try read(UInt32.self)
            var link: String?
            if linkLength != UInt32.max { link = String(decoding: try bytes(Int(linkLength)), as: UTF8.self) }
            return FileEntry(kind: kind, size: size, modified: modified, fileID: fileID, linkTarget: link)
        }
    }
}
