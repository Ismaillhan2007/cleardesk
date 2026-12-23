import Foundation

public enum FileOperationError: Error, LocalizedError, Equatable, Sendable {
    case protectedLocation(String)
    case invalidName(String)
    case nameTaken(String)
    case sourceMissing(String)
    case notAFolder(String)
    case intoItself(String)
    case notInTrash(String)
    case toolFailed(String)

    public var errorDescription: String? {
        switch self {
        case .protectedLocation(let path):
            return "“\(path)” is a protected location, so ClearDesk won't change it."
        case .invalidName(let name):
            return "“\(name)” can't be used as a name. Try a shorter name, or one without “:”."
        case .nameTaken(let name):
            return "The name “\(name)” is already taken. Please choose a different name."
        case .sourceMissing(let name):
            return "“\(name)” can't be found. It may have been moved or deleted."
        case .notAFolder(let name):
            return "“\(name)” isn't a folder."
        case .intoItself(let name):
            return "“\(name)” can't be placed inside itself."
        case .notInTrash(let name):
            return "“\(name)” isn't in the Trash, so it won't be deleted permanently."
        case .toolFailed(let message):
            return message
        }
    }
}

/// Boundary enforcer for the whole-disk file browser.
///
/// `PathGuard` confines the sweep engine to Desktop + Vault. The browser can go anywhere the user can,
/// so `MutationGuard` answers a different question: "may this path be changed at all?" Reading is never blocked here.
public struct MutationGuard: Sendable {
    /// Folders that may be written *into* but never moved, renamed, or trashed themselves.
    private let anchoredPaths: Set<String>
    /// Folders whose entire contents are off limits.
    private let sealedPrefixes: [String]
    private let sealedExceptions: [String]

    public init(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        extraAnchors: [URL] = []
    ) {
        let homePath = Self.canonicalPath(home)
        let homeFolders = [
            "Applications", "Desktop", "Documents", "Downloads", "Library", "Movies",
            "Music", "Pictures", "Public", ".Trash", "DesktopVault",
            "Library/Mobile Documents", "Library/Mobile Documents/com~apple~CloudDocs"
        ].map { homePath + "/" + $0.lowercased() }

        var anchors: Set<String> = [
            "/", "/users", "/applications", "/library", "/system", "/volumes", "/private",
            "/private/tmp", "/private/var", "/tmp", "/var", "/etc", "/opt", "/usr", "/usr/local",
            "/applications/utilities", homePath
        ]
        anchors.formUnion(homeFolders)
        anchors.formUnion(extraAnchors.map(Self.canonicalPath))
        // A home reached through a link (e.g. relocated Documents) must protect the link target too.
        anchoredPaths = anchors
        sealedPrefixes = ["/system", "/bin", "/sbin", "/usr", "/dev", "/etc", "/private/etc", "/private/var/db", "/var/db"]
        sealedExceptions = ["/usr/local"]
    }

    /// Symlinks in the *parent* are resolved; the item itself is not, because operations act on the link, not its target.
    static func canonicalPath(_ url: URL) -> String {
        let standardized = url.standardizedFileURL
        guard standardized.path != "/" else { return "/" }
        let parent = standardized.deletingLastPathComponent().resolvingSymlinksInPath().path
        let joined = parent == "/" ? "/" + standardized.lastPathComponent : parent + "/" + standardized.lastPathComponent
        return comparable(joined)
    }

    /// One spelling per location. Default macOS volumes ignore case, so compare that way everywhere: it can only
    /// over-protect. `/System/Volumes/Data/Users` and `/Users` are the same folder, so the longer form is shortened.
    static func comparable(_ path: String) -> String {
        let lowered = path.lowercased()
        let dataVolume = "/system/volumes/data"
        return lowered.hasPrefix(dataVolume + "/") ? String(lowered.dropFirst(dataVolume.count)) : lowered
    }

    private func isSealed(_ path: String) -> Bool {
        func inside(_ prefix: String) -> Bool { path == prefix || path.hasPrefix(prefix + "/") }
        return sealedPrefixes.contains(where: inside) && !sealedExceptions.contains { path.hasPrefix($0 + "/") }
    }

    private func isVolumeRoot(_ path: String) -> Bool {
        let parts = path.split(separator: "/")
        return parts.count == 2 && parts[0] == "volumes"
    }

    /// May this item be moved, renamed, trashed, or retagged?
    public func canModify(_ url: URL) -> Bool {
        let path = Self.canonicalPath(url)
        return !anchoredPaths.contains(path) && !isVolumeRoot(path) && !isSealed(path)
    }

    public func validateModifiable(_ url: URL) throws {
        guard canModify(url) else { throw FileOperationError.protectedLocation(url.lastPathComponent) }
    }

    /// May new items be placed inside this folder? (macOS permissions still apply on top.)
    public func validateDestinationFolder(_ folder: URL) throws {
        let resolved = folder.standardizedFileURL.resolvingSymlinksInPath()
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw FileOperationError.notAFolder(folder.lastPathComponent)
        }
        guard !isSealed(Self.comparable(resolved.path)) else {
            throw FileOperationError.protectedLocation(folder.lastPathComponent)
        }
    }

    /// Turns what the user typed into an on-disk name. Like Finder, a typed “/” is stored as “:”.
    public func diskName(fromTyped typed: String) throws -> String {
        let trimmed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasControl = trimmed.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
        guard !trimmed.isEmpty, trimmed != ".", trimmed != "..", !trimmed.contains(":"), !hasControl,
              trimmed.utf8.count <= 255 else {
            throw FileOperationError.invalidName(typed)
        }
        return trimmed.replacingOccurrences(of: "/", with: ":")
    }
}
