import Foundation
#if canImport(UniformTypeIdentifiers)
import UniformTypeIdentifiers
#endif

/// One row or icon in the file browser.
public struct FileItem: Identifiable, Hashable, Sendable {
    public let url: URL
    public let name: String
    /// True for real folders and for links that point at one.
    public let isDirectory: Bool
    public let isPackage: Bool
    public let isSymbolicLink: Bool
    public let isHidden: Bool
    public let isLocked: Bool
    public let byteSize: Int64
    public let createdAt: Date
    public let modifiedAt: Date
    public let addedAt: Date
    public let kindDescription: String
    public let tags: [String]

    public var id: String { url.path }
    /// Opens in the browser rather than in another app.
    public var isBrowsable: Bool { isDirectory && !isPackage }
    /// Finder shows an on-disk “:” as “/”.
    public var displayName: String { name.replacingOccurrences(of: ":", with: "/") }

    public var category: DeskItemKind {
        DeskItem.classifyKind(url: url, isDirectory: isDirectory, isPackage: isPackage)
    }

    public var formattedSize: String {
        isBrowsable ? "--" : ByteCountFormatter.string(fromByteCount: byteSize, countStyle: .file)
    }

    public init(
        url: URL,
        isDirectory: Bool,
        isPackage: Bool = false,
        isSymbolicLink: Bool = false,
        isHidden: Bool = false,
        isLocked: Bool = false,
        byteSize: Int64 = 0,
        createdAt: Date = .distantPast,
        modifiedAt: Date = .distantPast,
        addedAt: Date? = nil,
        kindDescription: String = "",
        tags: [String] = []
    ) {
        self.url = url
        self.name = url.lastPathComponent
        self.isDirectory = isDirectory
        self.isPackage = isPackage
        self.isSymbolicLink = isSymbolicLink
        self.isHidden = isHidden
        self.isLocked = isLocked
        self.byteSize = byteSize
        self.createdAt = createdAt
        self.modifiedAt = modifiedAt
        self.addedAt = addedAt ?? createdAt
        self.kindDescription = kindDescription
        self.tags = tags
    }

    static let resourceKeys: Set<URLResourceKey> = {
        var keys: Set<URLResourceKey> = [
            .isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .isHiddenKey,
            .fileSizeKey, .creationDateKey, .contentModificationDateKey
        ]
        #if canImport(Darwin)
        keys.formUnion([.isUserImmutableKey, .totalFileSizeKey, .addedToDirectoryDateKey, .localizedTypeDescriptionKey, .tagNamesKey])
        #endif
        return keys
    }()

    /// Reads one item from disk. Returns nil if it no longer exists.
    public static func load(_ url: URL) -> FileItem? {
        guard let values = try? url.resourceValues(forKeys: resourceKeys) else { return nil }
        let isLink = values.isSymbolicLink ?? false
        var isDirectory = values.isDirectory ?? false
        var isPackage = values.isPackage ?? false
        if isLink {
            let target = url.resolvingSymlinksInPath()
            let targetValues = try? target.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
            isDirectory = targetValues?.isDirectory ?? false
            isPackage = targetValues?.isPackage ?? false
        }
        let created = values.creationDate ?? values.contentModificationDate ?? .distantPast
        var locked = false
        var added: Date?
        var kind = isDirectory && !isPackage ? "Folder" : url.pathExtension.uppercased()
        var tags: [String] = []
        var size = Int64(values.fileSize ?? 0)
        #if canImport(Darwin)
        locked = values.isUserImmutable ?? false
        added = values.addedToDirectoryDate
        kind = values.localizedTypeDescription ?? kind
        tags = values.tagNames ?? []
        size = Int64(values.totalFileSize ?? values.fileSize ?? 0)
        #endif
        return FileItem(
            url: url,
            isDirectory: isDirectory,
            isPackage: isPackage,
            isSymbolicLink: isLink,
            isHidden: values.isHidden == true || url.lastPathComponent.hasPrefix("."),
            isLocked: locked,
            byteSize: size,
            createdAt: created,
            modifiedAt: values.contentModificationDate ?? .distantPast,
            addedAt: added,
            kindDescription: kind,
            tags: tags
        )
    }
}
