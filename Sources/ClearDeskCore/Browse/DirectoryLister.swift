import Foundation

public enum DirectoryLister {
    /// Housekeeping files that Finder never shows, even with hidden files on.
    private static let neverShown: Set<String> = [".DS_Store", ".localized", "Icon\r"]

    /// Lists a folder. Throws (rather than returning an empty list) so “no permission” never looks like “empty”.
    public static func list(_ folder: URL, showHidden: Bool = false) throws -> [FileItem] {
        let target = folder.resolvingSymlinksInPath()
        let urls = try FileManager.default.contentsOfDirectory(
            at: target,
            includingPropertiesForKeys: Array(FileItem.resourceKeys),
            options: []
        )
        return urls.compactMap { url in
            guard !neverShown.contains(url.lastPathComponent), let item = FileItem.load(url) else { return nil }
            return item.isHidden && !showHidden ? nil : item
        }
    }

    /// Total size and item count of a folder tree. Stops early if `isCancelled` turns true. Never follows links.
    public static func measure(_ url: URL, isCancelled: () -> Bool = { false }) -> (bytes: Int64, items: Int) {
        var bytes: Int64 = 0
        var items = 0
        guard let walker = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: [.fileSizeKey, .isSymbolicLinkKey],
            options: []
        ) else { return (0, 0) }
        while let next = walker.nextObject() as? URL {
            if isCancelled() { break }
            items += 1
            bytes += Int64((try? next.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        }
        return (bytes, items)
    }
}
