import Darwin
import Foundation

/// Decides which names a task looks at.
public struct FilterMatcher: Sendable {
    public let rules: FilterRules
    private let extensions: Set<String>

    public init(_ rules: FilterRules) {
        self.rules = rules
        extensions = Set(rules.extensions.map { $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". ")) }.filter { !$0.isEmpty })
    }

    static func glob(_ pattern: String, _ string: String) -> Bool {
        fnmatch(pattern, string, FNM_CASEFOLD) == 0
    }

    /// Whether a folder (by name and path inside the task) is walked.
    public func includesFolder(name: String, path: String, isHidden: Bool) -> Bool {
        if ReservedNames.isReserved(name: name) { return false }
        if isHidden && !rules.includeHidden { return false }
        for pattern in rules.excludeFolders where !pattern.isEmpty {
            if Self.glob(pattern, name) || Self.glob(pattern, path) { return false }
        }
        for pattern in rules.excludeNames where !pattern.isEmpty && Self.glob(pattern, name) { return false }
        return true
    }

    /// Whether a file or link is included.
    public func includesFile(name: String, size: Int64, isHidden: Bool) -> Bool {
        if isHidden && !rules.includeHidden { return false }
        if let min = rules.minimumSize, size < min { return false }
        if let max = rules.maximumSize, size > max { return false }
        return includesByName(name)
    }

    /// The rules that only look at the name, which is the same on both sides.
    func includesByName(_ name: String) -> Bool {
        if ReservedNames.isReserved(name: name) { return false }
        if name.hasPrefix(".") && !rules.includeHidden { return false }
        for pattern in rules.excludeNames where !pattern.isEmpty && Self.glob(pattern, name) { return false }
        let includes = rules.includeNames.filter { !$0.isEmpty }
        if !includes.isEmpty && !includes.contains(where: { Self.glob($0, name) }) { return false }
        if !extensions.isEmpty {
            let ext = (name as NSString).pathExtension.lowercased()
            if extensions.contains(ext) != rules.extensionsAreIncluded { return false }
        }
        return true
    }
}

public enum ScanError: Error, Sendable, Equatable {
    case cannotOpen(String)
}

/// Walks a folder tree off the main actor and records size, date and file ID for every item.
///
/// Every folder is read to its end or reported: a folder that can't be read, or stops part-way (a share that
/// dropped, a failing disk), is listed in the notes and in `unlisted`, so the comparison never mistakes the
/// items it didn't see for deleted ones.
public struct Scanner: Sendable {
    public var filters: FilterMatcher
    /// Whether cloud placeholders (files not downloaded from iCloud Drive or another provider) are listed.
    public var includePlaceholders: Bool

    public init(filters: FilterRules, includePlaceholders: Bool = false) {
        self.filters = FilterMatcher(filters)
        self.includePlaceholders = includePlaceholders
    }

    /// `progress` is called every few thousand items with the number seen so far.
    public func scan(root: URL, progress: (@Sendable (Int) -> Void)? = nil) throws -> ScanResult {
        try scan(root: root, reader: FolderReader(), progress: progress)
    }

    func scan(root: URL, reader: FolderReader, progress: (@Sendable (Int) -> Void)? = nil) throws -> ScanResult {
        let rootPath = root.standardizedFileURL.path
        var result = ScanResult()
        result.entries.reserveCapacity(4096)
        var seen = 0
        var folders = [""]
        while let folder = folders.popLast() {
            let fullPath = folder.isEmpty ? rootPath : rootPath + "/" + folder
            let failure = try reader.read(fullPath, isRoot: folder.isEmpty) { item in
                seen += 1
                if seen % 2048 == 0 {
                    if Task.isCancelled { throw CancellationError() }
                    progress?(seen)
                }
                add(item, path: folder.isEmpty ? item.name : folder + "/" + item.name, fullPath: fullPath, to: &result, folders: &folders)
            }
            if let failure {
                // A root that can't be read isn't an empty folder.
                if folder.isEmpty { throw ScanError.cannotOpen("\(rootPath): \(String(cString: strerror(failure)).lowercased())") }
                result.leaveOut(folder, Self.reason(failure))
            }
        }
        progress?(seen)
        return result
    }

    private static func reason(_ code: Int32) -> ScanNote.Reason {
        code == EPERM || code == EACCES ? .permissionDenied : .unreadable
    }

    private func add(_ item: FolderReader.Item, path: String, fullPath: String, to result: inout ScanResult, folders: inout [String]) {
        let name = item.name
        if item.error != 0 {
            result.leaveOut(path, Self.reason(item.error))
            return
        }
        if name.hasPrefix(ReservedNames.partialPrefix) {
            result.partialFiles.append(path)
            return
        }
        // Whether an item is hidden by its flag, or is over a size limit, can differ between the two sides, so
        // such an item is remembered as left out; one left out by name is left out on both.
        let isFlaggedHidden = (item.flags & UInt32(UF_HIDDEN)) != 0
        let hidden = name.hasPrefix(".") || isFlaggedHidden
        switch item.kind {
        case .folder?:
            guard filters.includesFolder(name: name, path: path, isHidden: hidden) else {
                if isFlaggedHidden, filters.includesFolder(name: name, path: path, isHidden: name.hasPrefix(".")) { result.unlisted.insert(path) }
                return
            }
            result.entries[path] = FileEntry(kind: .folder, size: 0, modified: item.modified, fileID: item.fileID)
            folders.append(path)
        case .symlink?:
            guard filters.includesFile(name: name, size: 0, isHidden: hidden) else {
                if filters.includesByName(name) { result.unlisted.insert(path) }
                return
            }
            let target = Self.readLink(fullPath + "/" + name)
            result.entries[path] = FileEntry(kind: .symlink, size: Int64(target.utf8.count), modified: item.modified,
                                             fileID: item.fileID, linkTarget: target)
        case .file?:
            guard filters.includesFile(name: name, size: item.size, isHidden: hidden) else {
                if filters.includesByName(name) { result.unlisted.insert(path) }
                return
            }
            if (item.flags & Self.datalessFlag) != 0 && !includePlaceholders {
                result.leaveOut(path, .cloudPlaceholder)
                return
            }
            result.entries[path] = FileEntry(kind: .file, size: item.size, modified: item.modified, fileID: item.fileID)
        case nil:
            return  // sockets, pipes, devices
        }
    }

    /// A symlink's target, without Foundation (no autoreleased objects in the walk).
    static func readLink(_ path: String) -> String {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
        let length = readlink(path, &buffer, Int(PATH_MAX))
        guard length >= 0 else { return "" }
        return String(decoding: buffer[0..<length].map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// `SF_DATALESS`: the file's contents live in the cloud and are fetched when read.
    static let datalessFlag: UInt32 = 0x4000_0000
}

/// Lists one folder's items with their metadata, and says when the listing isn't complete.
struct FolderReader: Sendable {
    struct Item {
        var name: String
        /// nil for sockets, pipes and devices.
        var kind: EntryKind?
        var size: Int64 = 0
        var modified: Double = 0
        var fileID: UInt64 = 0
        var flags: UInt32 = 0
        /// Set when this one item's metadata couldn't be read.
        var error: Int32 = 0
    }

    /// Tests turn this off to compare the two ways of reading.
    var allowsBulk = true

    /// Calls `body` for every item. Returns nil when the whole folder was read, otherwise the error that stopped it.
    func read(_ path: String, isRoot: Bool, _ body: (Item) throws -> Void) throws -> Int32? {
        // The task's own folder may be reached through a link; nothing below it is followed.
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | (isRoot ? 0 : O_NOFOLLOW))
        guard fd >= 0 else { return errno }
        if allowsBulk, Self.isAppleFileSystem(fd) {
            defer { close(fd) }
            return try readBulk(fd, body)
        }
        return try readEach(fd, body)
    }

    private static func isAppleFileSystem(_ fd: Int32) -> Bool {
        var fs = statfs()
        guard fstatfs(fd, &fs) == 0 else { return false }
        let name = withUnsafeBytes(of: fs.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return name == "apfs" || name == "hfs"
    }

    /// One system call for hundreds of items, instead of one per item.
    private func readBulk(_ fd: Int32, _ body: (Item) throws -> Void) throws -> Int32? {
        var list = attrlist()
        list.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        list.commonattr = attrgroup_t(ATTR_CMN_NAME) | attrgroup_t(ATTR_CMN_OBJTYPE) | attrgroup_t(ATTR_CMN_MODTIME)
            | attrgroup_t(ATTR_CMN_FLAGS) | attrgroup_t(ATTR_CMN_FILEID) | attrgroup_t(ATTR_CMN_ERROR)
            | attrgroup_t(ATTR_CMN_RETURNED_ATTRS)
        list.fileattr = attrgroup_t(ATTR_FILE_DATALENGTH)
        let capacity = 128 * 1024
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: 8)
        defer { buffer.deallocate() }
        while true {
            let count = getattrlistbulk(fd, &list, buffer, capacity, 0)
            if count == 0 { return nil }
            if count < 0 {
                if errno == EINTR { continue }
                return errno
            }
            var entry = UnsafeRawPointer(buffer)
            for _ in 0..<count {
                let length = Int(entry.loadUnaligned(as: UInt32.self))
                try body(Self.parse(entry))
                entry += length
            }
        }
    }

    /// Attributes come packed in the order of their bits; only those in the returned set are present.
    private static func parse(_ entry: UnsafeRawPointer) -> Item {
        var field = entry + 4
        let returned = field.loadUnaligned(as: attribute_set_t.self)
        field += MemoryLayout<attribute_set_t>.size
        func has(_ bit: Int32) -> Bool { returned.commonattr & attrgroup_t(bit) != 0 }
        func take<T: BitwiseCopyable>(_: T.Type) -> T {
            defer { field += MemoryLayout<T>.size }
            return field.loadUnaligned(as: T.self)
        }
        var item = Item(name: "", kind: nil)
        if has(ATTR_CMN_ERROR) { item.error = Int32(bitPattern: take(UInt32.self)) }
        if has(ATTR_CMN_NAME) {
            let reference = field.loadUnaligned(as: attrreference_t.self)
            let start = field + Int(reference.attr_dataoffset)
            item.name = String(decoding: UnsafeRawBufferPointer(start: start, count: max(0, Int(reference.attr_length) - 1)), as: UTF8.self)
            field += MemoryLayout<attrreference_t>.size
        }
        if has(ATTR_CMN_OBJTYPE) {
            switch take(fsobj_type_t.self) {
            case fsobj_type_t(VREG.rawValue): item.kind = .file
            case fsobj_type_t(VDIR.rawValue): item.kind = .folder
            case fsobj_type_t(VLNK.rawValue): item.kind = .symlink
            default: item.kind = nil
            }
        }
        if has(ATTR_CMN_MODTIME) {
            let time = take(timespec.self)
            item.modified = Double(time.tv_sec) + Double(time.tv_nsec) / 1_000_000_000
        }
        if has(ATTR_CMN_FLAGS) { item.flags = take(UInt32.self) }
        if has(ATTR_CMN_FILEID) { item.fileID = take(UInt64.self) }
        if returned.fileattr & attrgroup_t(ATTR_FILE_DATALENGTH) != 0 { item.size = take(Int64.self) }
        return item
    }

    /// For other file systems (shares, exFAT, FAT): one `stat` per item. Takes over the descriptor.
    private func readEach(_ fd: Int32, _ body: (Item) throws -> Void) throws -> Int32? {
        guard let directory = fdopendir(fd) else {
            let code = errno
            close(fd)
            return code
        }
        defer { closedir(directory) }
        while true {
            // `readdir` returns NULL both at the end and on an error; only errno tells them apart.
            errno = 0
            guard let entry = readdir(directory) else { return errno == 0 ? nil : errno }
            let length = Int(entry.pointee.d_namlen)
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: UInt8.self, capacity: length) { String(decoding: UnsafeBufferPointer(start: $0, count: length), as: UTF8.self) }
            }
            if name == "." || name == ".." { continue }
            var item = Item(name: name, kind: nil)
            var st = stat()
            if fstatat(fd, name, &st, AT_SYMLINK_NOFOLLOW) != 0 {
                item.error = errno
            } else {
                switch st.st_mode & S_IFMT {
                case S_IFREG: item.kind = .file
                case S_IFDIR: item.kind = .folder
                case S_IFLNK: item.kind = .symlink
                default: item.kind = nil
                }
                item.size = Int64(st.st_size)
                item.modified = Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1_000_000_000
                item.fileID = UInt64(st.st_ino)
                item.flags = st.st_flags
            }
            try body(item)
        }
    }
}
