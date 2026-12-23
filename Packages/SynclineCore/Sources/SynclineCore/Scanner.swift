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
        if ReservedNames.isReserved(name: name) { return false }
        if isHidden && !rules.includeHidden { return false }
        for pattern in rules.excludeNames where !pattern.isEmpty && Self.glob(pattern, name) { return false }
        let includes = rules.includeNames.filter { !$0.isEmpty }
        if !includes.isEmpty && !includes.contains(where: { Self.glob($0, name) }) { return false }
        if !extensions.isEmpty {
            let ext = (name as NSString).pathExtension.lowercased()
            if extensions.contains(ext) != rules.extensionsAreIncluded { return false }
        }
        if let min = rules.minimumSize, size < min { return false }
        if let max = rules.maximumSize, size > max { return false }
        return true
    }
}

public enum ScanError: Error, Sendable, Equatable {
    case cannotOpen(String)
}

/// Walks a folder tree with `fts`, off the main actor, and records size, date and file ID for every item.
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
        let rootPath = root.standardizedFileURL.path
        var result = ScanResult()
        result.entries.reserveCapacity(4096)

        let pathCString = strdup(rootPath)
        defer { free(pathCString) }
        var argv: [UnsafeMutablePointer<CChar>?] = [pathCString, nil]
        guard let fts = fts_open(&argv, FTS_PHYSICAL | FTS_NOCHDIR, nil) else {
            throw ScanError.cannotOpen(rootPath)
        }
        defer { fts_close(fts) }

        let prefixLength = rootPath == "/" ? 1 : rootPath.utf8.count + 1
        var seen = 0
        while let entry = fts_read(fts) {
            seen += 1
            if seen % 2048 == 0 {
                if Task.isCancelled { throw CancellationError() }
                progress?(seen)
            }
            let ent = entry.pointee
            if ent.fts_level == 0 { continue }
            let info = Int32(ent.fts_info)
            if info == FTS_DP { continue }

            let fullPath = String(cString: ent.fts_path)
            let relative = String(decoding: fullPath.utf8.dropFirst(prefixLength), as: UTF8.self)
            let name = relative.lastIndex(of: "/").map { String(relative[relative.index(after: $0)...]) } ?? relative

            if info == FTS_DNR || info == FTS_ERR || info == FTS_NS {
                let reason: ScanNote.Reason = (ent.fts_errno == EPERM) ? .permissionDenied : .unreadable
                result.notes.append(ScanNote(path: relative, reason: reason))
                continue
            }
            guard let st = ent.fts_statp?.pointee else { continue }
            let hidden = name.hasPrefix(".") || (st.st_flags & UInt32(UF_HIDDEN)) != 0

            if name.hasPrefix(ReservedNames.partialPrefix) {
                result.partialFiles.append(relative)
                continue
            }

            let modified = Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1_000_000_000

            switch info {
            case FTS_D:
                guard filters.includesFolder(name: name, path: relative, isHidden: hidden) else {
                    fts_set(fts, entry, FTS_SKIP)
                    continue
                }
                result.entries[relative] = FileEntry(kind: .folder, size: 0, modified: modified, fileID: UInt64(st.st_ino))
            case FTS_SL, FTS_SLNONE:
                guard filters.includesFile(name: name, size: 0, isHidden: hidden) else { continue }
                let target = Self.readLink(fullPath)
                result.entries[relative] = FileEntry(kind: .symlink, size: Int64(st.st_size), modified: modified,
                                                     fileID: UInt64(st.st_ino), linkTarget: target)
            case FTS_F, FTS_DEFAULT:
                guard (st.st_mode & S_IFMT) == S_IFREG else { continue }  // sockets, pipes, devices
                guard filters.includesFile(name: name, size: Int64(st.st_size), isHidden: hidden) else { continue }
                if (st.st_flags & Self.datalessFlag) != 0 && !includePlaceholders {
                    result.notes.append(ScanNote(path: relative, reason: .cloudPlaceholder))
                    continue
                }
                result.entries[relative] = FileEntry(kind: .file, size: Int64(st.st_size), modified: modified,
                                                     fileID: UInt64(st.st_ino))
            default:
                continue
            }
        }
        progress?(seen)
        return result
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
