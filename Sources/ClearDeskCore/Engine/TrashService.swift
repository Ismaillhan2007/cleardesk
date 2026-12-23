import Foundation

/// Moves items to a recoverable trash and reports where they landed, so the move can be undone.
public protocol TrashService: Sendable {
    func trash(_ url: URL) throws -> URL
}

#if canImport(Darwin)
public struct SystemTrash: TrashService {
    public init() {}

    public func trash(_ url: URL) throws -> URL {
        var resulting: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &resulting)
        guard let landed = resulting as URL? else {
            throw FileOperationError.toolFailed("macOS didn't report where “\(url.lastPathComponent)” went in the Trash.")
        }
        return landed
    }
}
#endif

/// Trash backed by an ordinary folder. Used by tests so they never touch the real Trash.
public struct FolderTrash: TrashService {
    public let folder: URL

    public init(folder: URL) {
        self.folder = folder
    }

    public func trash(_ url: URL) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = UniqueName.available(for: url.lastPathComponent, in: folder, isDirectory: UniqueName.isRealDirectory(url))
        try FileManager.default.moveItem(at: url, to: target)
        return target
    }
}

public enum DefaultTrash {
    public static func make() -> any TrashService {
        #if canImport(Darwin)
        return SystemTrash()
        #else
        return FolderTrash(folder: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash"))
        #endif
    }
}
