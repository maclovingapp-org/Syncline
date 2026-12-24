import Darwin
import Foundation

/// Whether a task's folder can be used right now. A folder on a disk that isn't connected is
/// "not available", never "empty": a run never treats a missing disk as a folder with nothing in it.
public enum Availability: Sendable, Equatable {
    case available
    case notMounted(volume: String)
    case differentDisk(volume: String)
    case missingFolder
    case notAFolder
    case permissionDenied

    public var isAvailable: Bool { self == .available }

    public func message(for side: Side, endpoint: FolderEndpoint) -> String {
        let sideName = side.title.lowercased()
        switch self {
        case .available: return "Available"
        case let .notMounted(volume): return "The \(sideName) folder's disk, \(volume), isn't connected."
        case let .differentDisk(volume): return "A different disk is connected where \(volume) should be."
        case .missingFolder: return "The \(sideName) folder, \(endpoint.displayName), was moved or deleted."
        case .notAFolder: return "The \(sideName) item, \(endpoint.displayName), is no longer a folder."
        case .permissionDenied: return "macOS doesn't allow Syncline to read the \(sideName) folder."
        }
    }

    public var shortTitle: String {
        switch self {
        case .available: "Available"
        case .notMounted: "Disk not connected"
        case .differentDisk: "Different disk"
        case .missingFolder: "Folder missing"
        case .notAFolder: "Not a folder"
        case .permissionDenied: "No permission"
        }
    }
}

public enum VolumeCheck {
    /// Describes a folder the person picked, with the identity of its volume.
    public static func endpoint(for url: URL) -> FolderEndpoint {
        let url = url.standardizedFileURL
        let keys: Set<URLResourceKey> = [.volumeUUIDStringKey, .volumeNameKey, .volumeURLKey, .volumeIsRemovableKey,
                                         .volumeIsEjectableKey, .volumeIsLocalKey]
        let values = try? url.resourceValues(forKeys: keys)
        return FolderEndpoint(
            path: url.path,
            volumeUUID: values?.volumeUUIDString,
            volumeName: values?.volumeName,
            volumePath: values?.volume?.standardizedFileURL.path,
            isRemovable: (values?.volumeIsRemovable ?? false) || (values?.volumeIsEjectable ?? false),
            isNetwork: values?.volumeIsLocal == false
        )
    }

    public static func check(_ endpoint: FolderEndpoint) -> Availability {
        let fm = FileManager.default
        let volumeName = endpoint.volumeName ?? endpoint.displayName

        // A folder on another disk: that disk must be mounted at its mount point.
        if let volumePath = endpoint.volumePath, volumePath != "/" {
            if !isMountPoint(volumePath) {
                return .notMounted(volume: volumeName)
            }
        }
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: endpoint.path, isDirectory: &isDirectory) else {
            if let volumePath = endpoint.volumePath, volumePath != "/", !isMountPoint(volumePath) {
                return .notMounted(volume: volumeName)
            }
            return .missingFolder
        }
        guard isDirectory.boolValue else { return .notAFolder }

        let values = try? endpoint.url.resourceValues(forKeys: [.volumeUUIDStringKey, .volumeURLKey])
        if let expected = endpoint.volumeUUID, let current = values?.volumeUUIDString, expected != current {
            // The path is there but on another volume: either a different disk took the name, or the
            // disk is gone and the path now points at a plain folder on the startup disk.
            if values?.volume?.path == "/" { return .notMounted(volume: volumeName) }
            return .differentDisk(volume: volumeName)
        }

        guard let dir = opendir(endpoint.path) else {
            return (errno == EPERM || errno == EACCES) ? .permissionDenied : .missingFolder
        }
        // Reading an entry is what triggers privacy protection; opendir alone can succeed.
        errno = 0
        _ = readdir(dir)
        let readError = errno
        closedir(dir)
        if readError == EPERM || readError == EACCES { return .permissionDenied }
        return .available
    }

    /// Whether the two folders are the same, or one is inside the other, however their paths are written
    /// (through links, or in other capitals).
    public static func overlap(_ a: FolderEndpoint, _ b: FolderEndpoint) -> Bool {
        guard let left = realpath(a.path, nil), let right = realpath(b.path, nil) else { return false }
        defer { free(left); free(right) }
        let x = String(cString: left), y = String(cString: right)
        return x == y || x.hasPrefix(y == "/" ? y : y + "/") || y.hasPrefix(x == "/" ? x : x + "/")
    }

    /// Whether the folder's disk treats names that differ only in capitals as the same.
    static func ignoresCase(_ url: URL) -> Bool { pathconf(url.path, _PC_CASE_SENSITIVE) == 0 }

    /// A path is a mount point when it's on a different device from its parent folder.
    static func isMountPoint(_ path: String) -> Bool {
        var st = stat()
        var parent = stat()
        guard lstat(path, &st) == 0 else { return false }
        let parentPath = (path as NSString).deletingLastPathComponent
        guard lstat(parentPath.isEmpty ? "/" : parentPath, &parent) == 0 else { return false }
        return st.st_dev != parent.st_dev
    }

    /// Folders macOS protects with Full Disk Access (reading them fails without it).
    public static func needsFullDiskAccess(_ url: URL) -> Bool {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let protected = ["Library/Mail", "Library/Messages", "Library/Safari", "Library/Cookies", "Library/HomeKit",
                         "Library/IdentityServices", "Library/Metadata/CoreSpotlight", "Library/Suggestions",
                         "Library/Application Support/AddressBook", "Library/Application Support/CallHistoryDB",
                         "Library/Application Support/com.apple.TCC", "Library/Containers/com.apple.mail",
                         "Library/Group Containers/group.com.apple.notes"]
        let path = url.standardizedFileURL.path
        return protected.contains { path == "\(home)/\($0)" || path.hasPrefix("\(home)/\($0)/") }
            || path.hasPrefix("/Library/Application Support/com.apple.TCC")
    }
}
