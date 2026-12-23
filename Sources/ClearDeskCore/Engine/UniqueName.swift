import Foundation

public enum UniqueName {
    /// `fileExists` follows links and so misses broken ones; this sees every directory entry.
    public static func isTaken(_ url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil
            || FileManager.default.fileExists(atPath: url.path)
    }

    /// True for folders themselves, not for links to them.
    public static func isRealDirectory(_ url: URL) -> Bool {
        let type = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType
        return type == .typeDirectory
    }

    public static func split(_ name: String, isDirectory: Bool = false) -> (stem: String, ext: String) {
        let nsName = name as NSString
        let ext = nsName.pathExtension
        // “Meeting 3.4 notes” is a folder name, not a “.4 notes” file.
        guard !isDirectory, !ext.isEmpty, !ext.contains(" ") else { return (name, "") }
        return (nsName.deletingPathExtension, ext)
    }

    public static func join(_ stem: String, _ ext: String) -> String {
        ext.isEmpty ? stem : "\(stem).\(ext)"
    }

    /// First free name in `folder`: `Report.pdf`, `Report (2).pdf`, `Report (3).pdf`…
    public static func available(for name: String, in folder: URL, isDirectory: Bool = false) -> URL {
        let direct = folder.appendingPathComponent(name)
        guard isTaken(direct) else { return direct }
        let (stem, ext) = split(name, isDirectory: isDirectory)
        return numbered(from: 2, in: folder) { join("\(stem) (\($0))", ext) }
    }

    /// Finder-style duplicate name: `Report copy.pdf`, `Report copy 2.pdf`…
    public static func duplicate(of name: String, in folder: URL, isDirectory: Bool = false) -> URL {
        let (stem, ext) = split(name, isDirectory: isDirectory)
        let base = folder.appendingPathComponent(join("\(stem) copy", ext))
        guard isTaken(base) else { return base }
        return numbered(from: 2, in: folder) { join("\(stem) copy \($0)", ext) }
    }

    private static func numbered(from start: Int, in folder: URL, name: (Int) -> String) -> URL {
        var counter = start
        while true {
            let candidate = folder.appendingPathComponent(name(counter))
            if !isTaken(candidate) { return candidate }
            counter += 1
        }
    }
}
