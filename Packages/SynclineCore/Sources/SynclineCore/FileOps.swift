import CryptoKit
import Darwin
import Foundation

/// An error from a file operation, in plain words.
public struct FileOpError: Error, Sendable, CustomStringConvertible, Equatable {
    public var message: String
    public var code: Int32

    public init(_ message: String, code: Int32 = 0) {
        self.message = message
        self.code = code
    }

    public var description: String { message }

    static func posix(_ action: String, _ code: Int32 = errno) -> FileOpError {
        let reason: String
        switch code {
        case ENOSPC: reason = "the disk is full"
        case EACCES, EPERM: reason = "permission was denied"
        case ENOENT: reason = "it no longer exists"
        case EEXIST: reason = "something with that name is already there"
        case EROFS: reason = "the disk is read-only"
        case EIO: reason = "the disk reported a read or write error"
        case ENAMETOOLONG: reason = "the name is too long for that disk"
        case ENOTEMPTY: reason = "the folder isn't empty"
        default: reason = String(cString: strerror(code)).lowercased()
        }
        return FileOpError("\(action): \(reason)", code: code)
    }
}

/// Low-level file operations that keep everything about a file: data, dates, permissions, flags,
/// extended attributes (Finder tags, resource forks, quarantine), ACLs, and symlinks as symlinks.
public enum FileOps {
    /// Reads an item's metadata without following symlinks.
    public static func lstatEntry(_ url: URL) -> FileEntry? {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return nil }
        let modified = Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1_000_000_000
        switch st.st_mode & S_IFMT {
        case S_IFDIR: return FileEntry(kind: .folder, size: 0, modified: modified, fileID: UInt64(st.st_ino))
        case S_IFLNK:
            let target = (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) ?? ""
            return FileEntry(kind: .symlink, size: Int64(st.st_size), modified: modified, fileID: UInt64(st.st_ino), linkTarget: target)
        default: return FileEntry(kind: .file, size: Int64(st.st_size), modified: modified, fileID: UInt64(st.st_ino))
        }
    }

    public static func exists(_ url: URL) -> Bool {
        var st = stat()
        return lstat(url.path, &st) == 0
    }

    public static func device(of url: URL) -> dev_t? {
        var st = stat()
        return lstat(url.path, &st) == 0 ? st.st_dev : nil
    }

    /// Copies one file or symlink to `destination`, which must not exist. Uses an APFS clone when both
    /// sides are on the same volume.
    /// Stops part-way when the task is cancelled.
    ///
    /// The copy gets the dates the source had before the copy began: if the source is written to meanwhile, the
    /// next comparison sees a different date and copies it again, instead of taking a mixed copy for a finished one.
    public static func copyItem(from source: URL, to destination: URL, clone: Bool) throws {
        var before = stat()
        guard lstat(source.path, &before) == 0 else { throw FileOpError.posix("Couldn't copy \(source.lastPathComponent)") }
        var flags = copyfile_flags_t(COPYFILE_ALL | COPYFILE_NOFOLLOW | COPYFILE_EXCL)
        if clone { flags |= copyfile_flags_t(COPYFILE_CLONE) }
        let state = copyfile_state_alloc()
        defer { copyfile_state_free(state) }
        let stopWhenCancelled: copyfile_callback_t = { _, _, _, _, _, _ in Task.isCancelled ? COPYFILE_QUIT : COPYFILE_CONTINUE }
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(stopWhenCancelled, to: UnsafeRawPointer.self))
        guard copyfile(source.path, destination.path, state, flags) == 0 else {
            let code = errno
            if Task.isCancelled { throw CancellationError() }
            throw FileOpError.posix("Couldn't copy \(source.lastPathComponent)", code)
        }
        try setDates(destination, created: before.st_birthtimespec, modified: before.st_mtimespec)
    }

    /// Creates a folder with the source folder's permissions, extended attributes and ACLs.
    public static func makeFolder(at destination: URL, like source: URL?) throws {
        if mkdir(destination.path, 0o755) != 0 {
            let code = errno
            if code == EEXIST, lstatEntry(destination)?.kind == .folder { return }
            throw FileOpError.posix("Couldn't create the folder \(destination.lastPathComponent)", code)
        }
        if let source {
            _ = copyfile(source.path, destination.path, nil, copyfile_flags_t(COPYFILE_METADATA | COPYFILE_NOFOLLOW))
        }
    }

    /// Creates every missing folder above `url`, copying each folder's metadata from the same path under `sourceRoot`.
    public static func ensureParents(of relativePath: String, in root: URL, sourceRoot: URL?) throws {
        let parts = relativePath.split(separator: "/").dropLast()
        var current = root
        var sourceCurrent = sourceRoot
        for part in parts {
            current.appendPathComponent(String(part), isDirectory: true)
            sourceCurrent?.appendPathComponent(String(part), isDirectory: true)
            if lstatEntry(current)?.kind == .folder { continue }
            let source = sourceCurrent.flatMap { lstatEntry($0)?.kind == .folder ? $0 : nil }
            try makeFolder(at: current, like: source)
        }
    }

    /// Sets the creation and modification dates of `destination` (not following symlinks) to the source's.
    public static func copyDates(from source: URL, to destination: URL) throws {
        var st = stat()
        guard lstat(source.path, &st) == 0 else { return }
        try setDates(destination, created: st.st_birthtimespec, modified: st.st_mtimespec)
    }

    public static func setDates(_ url: URL, created: timespec?, modified: timespec) throws {
        var list = attrlist()
        list.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        var times: [timespec] = []
        if let created {
            list.commonattr |= attrgroup_t(ATTR_CMN_CRTIME)
            times.append(created)
        }
        list.commonattr |= attrgroup_t(ATTR_CMN_MODTIME)
        times.append(modified)
        let result = times.withUnsafeMutableBytes { buffer in
            setattrlist(url.path, &list, buffer.baseAddress, buffer.count, UInt32(FSOPT_NOFOLLOW))
        }
        if result != 0 {
            // Some file systems (FAT, some shares) can't store a creation date; the modification date is what counts.
            if lutimesModified(url, modified) != 0 {
                throw FileOpError.posix("Couldn't set the dates of \(url.lastPathComponent)")
            }
        }
    }

    private static func lutimesModified(_ url: URL, _ modified: timespec) -> Int32 {
        var times = [timeval(tv_sec: modified.tv_sec, tv_usec: Int32(modified.tv_nsec / 1000)),
                     timeval(tv_sec: modified.tv_sec, tv_usec: Int32(modified.tv_nsec / 1000))]
        return lutimes(url.path, &times)
    }

    /// Atomically swaps two items on the same volume. Returns false when the file system can't.
    public static func swap(_ a: URL, _ b: URL) -> Bool {
        renamex_np(a.path, b.path, UInt32(RENAME_SWAP)) == 0
    }

    public static func rename(_ from: URL, to: URL) throws {
        guard Darwin.rename(from.path, to.path) == 0 else {
            throw FileOpError.posix("Couldn't move \(from.lastPathComponent)")
        }
    }

    /// Moves without replacing anything already at `to`.
    public static func renameExclusive(_ from: URL, to: URL) throws {
        guard renamex_np(from.path, to.path, UInt32(RENAME_EXCL)) == 0 else {
            let code = errno
            // "photo.jpg" to "Photo.jpg" on a disk that ignores capitals: what's already there is the item itself.
            if code == EEXIST, let a = lstatEntry(from), let b = lstatEntry(to), a.fileID == b.fileID, device(of: from) == device(of: to),
               from.path.lowercased() == to.path.lowercased() {
                return try rename(from, to: to)
            }
            if code == ENOTSUP || code == EINVAL {
                guard !exists(to) else { throw FileOpError.posix("Couldn't move \(from.lastPathComponent)", EEXIST) }
                return try rename(from, to: to)
            }
            throw FileOpError.posix("Couldn't move \(from.lastPathComponent)", code)
        }
    }

    /// Removes a file, symlink or (recursively) folder.
    public static func remove(_ url: URL) throws {
        if lstatEntry(url)?.kind == .folder {
            try FileManager.default.removeItem(at: url)
        } else if unlink(url.path) != 0, errno != ENOENT {
            throw FileOpError.posix("Couldn't remove \(url.lastPathComponent)")
        }
    }

    /// SHA-256 of a file's data (hex). Reads in 1 MB pieces into one buffer, so memory stays flat for large files.
    public static func sha256(of url: URL) throws -> String {
        let fd = open(url.path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { throw FileOpError("Couldn't read \(url.lastPathComponent) to check it", code: errno) }
        defer { close(fd) }
        let size = 1 << 20
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16)
        defer { buffer.deallocate() }
        var hasher = SHA256()
        while true {
            if Task.isCancelled { throw CancellationError() }
            let count = Darwin.read(fd, buffer, size)
            if count < 0 {
                if errno == EINTR { continue }
                throw FileOpError("Couldn't read \(url.lastPathComponent) to check it", code: errno)
            }
            if count == 0 { break }
            hasher.update(bufferPointer: UnsafeRawBufferPointer(start: buffer, count: count))
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// A temporary name beside `destination` for a copy in progress. Never longer than 255 bytes.
    /// With `replacing`, the name says it may hold the old version of a file (see `ReservedNames.replacedPrefix`).
    public static func partialURL(for destination: URL, replacing: Bool = false) -> URL {
        let prefix = (replacing ? ReservedNames.replacedPrefix : ReservedNames.partialPrefix) + UUID().uuidString.prefix(8) + "-"
        var name = destination.lastPathComponent
        while (prefix + name).utf8.count > 250 { name.removeFirst() }
        return destination.deletingLastPathComponent().appendingPathComponent(prefix + name)
    }

    /// The path a leftover from `partialURL(for:replacing: true)` belongs to, or nil for an ordinary partial copy.
    static func replacedPath(ofLeftover path: String) -> String? {
        let name = (path as NSString).lastPathComponent
        guard name.hasPrefix(ReservedNames.replacedPrefix) else { return nil }
        let original = name.dropFirst(ReservedNames.replacedPrefix.count + 9)
        guard !original.isEmpty else { return nil }
        let folder = (path as NSString).deletingLastPathComponent
        return folder.isEmpty ? String(original) : folder + "/" + original
    }
}
