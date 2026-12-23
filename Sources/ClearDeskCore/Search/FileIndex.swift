import Foundation

/// In-memory filename index for whole-Mac search. Nothing is written to disk.
///
/// Folders are stored one bucket each, so a filesystem event only re-reads the folder that changed.
public final class FileIndex: @unchecked Sendable {
    struct Entry: Sendable {
        let name: String
        /// Case- and accent-folded UTF-8, prepared once so each keystroke is a plain byte scan.
        let folded: [UInt8]
        let isFolder: Bool
        let isWalkable: Bool
        let size: Int64
        let modifiedAt: Date
    }

    public struct Hit: Sendable, Hashable {
        public let url: URL
        public let score: Int
    }

    private struct Bucket {
        var foldedPath: [UInt8]
        var entries: [Entry]
    }

    private static let skippedNames: Set<String> = [
        "node_modules", "DerivedData", "__pycache__", "venv", "Pods", "Caches"
    ]

    private let lock = NSLock()
    private var buckets: [String: Bucket] = [:]
    private var total = 0
    private let limit: Int
    /// Never entered, e.g. ~/Library, unless they are a root themselves.
    private let excluded: Set<String>

    public init(excluding: [URL] = [], limit: Int = 1_500_000) {
        self.excluded = Set(excluding.map { $0.standardizedFileURL.path })
        self.limit = limit
    }

    public var count: Int { locked { total } }

    public func covers(_ folder: URL) -> Bool {
        locked { buckets[folder.standardizedFileURL.path] != nil }
    }

    /// Walks a folder tree, making results searchable as it goes.
    public func add(root: URL, isCancelled: () -> Bool = { Task.isCancelled }) {
        var pending = [root.standardizedFileURL]
        while let folder = pending.popLast() {
            if isCancelled() || count >= limit { return }
            pending += scan(folder)
        }
    }

    /// Call when a folder's contents changed (or it disappeared).
    public func refresh(folder: URL) {
        let url = folder.standardizedFileURL
        let known = locked { buckets[url.path] != nil }
        guard known else { return }
        let before = subfolders(of: url.path)
        let after = scan(url).map(\.path)
        for gone in Set(before).subtracting(after) { drop(tree: gone) }
        for new in Set(after).subtracting(before) { add(root: URL(fileURLWithPath: new)) }
    }

    public func search(_ query: SearchQuery, within scope: URL? = nil, limit: Int = 500, isCancelled: () -> Bool = { false }) -> [Hit] {
        guard !query.isEmpty else { return [] }
        let snapshot = locked { buckets }
        let matcher = NameMatcher(query.text)
        let scopePath = scope.map { $0.standardizedFileURL.path }
        let scopePrefix = scopePath.map { $0 == "/" ? "/" : $0 + "/" }
        var strong: [(path: String, name: String, score: Int, date: Date)] = []
        var fuzzy: [(path: String, name: String, score: Int, date: Date)] = []

        for (path, bucket) in snapshot {
            if isCancelled() { return [] }
            if let scopePath, let scopePrefix, path != scopePath, !path.hasPrefix(scopePrefix) { continue }
            let parentMask = matcher.tokenMask(in: bucket.foldedPath)
            for entry in bucket.entries {
                guard let match = matcher.score(entry.folded, parentMask: parentMask) else { continue }
                if query.hasFilters, !query.accepts(name: entry.name, isFolder: entry.isFolder, size: entry.size, modifiedAt: entry.modifiedAt) {
                    continue
                }
                if match.isFuzzy {
                    fuzzy.append((path, entry.name, match.score, entry.modifiedAt))
                } else {
                    strong.append((path, entry.name, match.score, entry.modifiedAt))
                }
            }
        }
        // Loose matches are only useful when little else matched; across a whole disk they are mostly noise.
        if strong.count < 20 { strong += fuzzy }
        strong.sort {
            if $0.score != $1.score { return $0.score > $1.score }
            if $0.date != $1.date { return $0.date > $1.date }
            return $0.path + "/" + $0.name < $1.path + "/" + $1.name
        }
        return strong.prefix(limit).map {
            Hit(url: URL(fileURLWithPath: $0.path).appendingPathComponent($0.name), score: $0.score)
        }
    }

    // MARK: Private

    private func subfolders(of path: String) -> [String] {
        locked { buckets[path]?.entries ?? [] }
            .filter(\.isWalkable)
            .map { path == "/" ? "/" + $0.name : path + "/" + $0.name }
            .filter { !excluded.contains($0) }
    }

    /// Reads one folder into its bucket and returns the subfolders worth walking.
    private func scan(_ folder: URL) -> [URL] {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .isHiddenKey, .fileSizeKey, .contentModificationDateKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys), options: []) else {
            drop(tree: folder.path)
            return []
        }
        var next: [URL] = []
        let entries: [Entry] = urls.compactMap { url in
            let name = url.lastPathComponent
            guard !name.hasPrefix("."), let values = try? url.resourceValues(forKeys: keys), values.isHidden != true else { return nil }
            let isFolder = values.isDirectory == true && values.isPackage != true && !name.hasSuffix(".app")
            let walkable = isFolder && values.isSymbolicLink != true && !Self.skippedNames.contains(name)
            if walkable {
                let path = folder.path == "/" ? "/" + name : folder.path + "/" + name
                if !excluded.contains(path) { next.append(URL(fileURLWithPath: path)) }
            }
            return Entry(
                name: name,
                folded: NameMatcher.fold(name),
                isFolder: isFolder,
                isWalkable: walkable,
                size: Int64(values.fileSize ?? 0),
                modifiedAt: values.contentModificationDate ?? .distantPast
            )
        }
        locked {
            total += entries.count - (buckets[folder.path]?.entries.count ?? 0)
            buckets[folder.path] = Bucket(foldedPath: NameMatcher.fold(folder.path), entries: entries)
        }
        return next
    }

    private func drop(tree path: String) {
        locked {
            for key in buckets.keys where key == path || key.hasPrefix(path + "/") {
                total -= buckets.removeValue(forKey: key)?.entries.count ?? 0
            }
        }
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

/// Scores folded names with the same tiers as `SearchEngine`: exact, prefix, word start, substring, all words, fuzzy, folder + name.
struct NameMatcher {
    private let query: [UInt8]
    private let tokens: [[UInt8]]

    init(_ text: String) {
        query = Self.fold(text.trimmingCharacters(in: .whitespacesAndNewlines))
        tokens = Array(query.split(separator: 32).map(Array.init).prefix(16))
    }

    static func fold(_ text: String) -> [UInt8] {
        let utf8 = text.utf8
        if utf8.allSatisfy({ $0 < 128 }) { return utf8.map { $0 >= 65 && $0 <= 90 ? $0 + 32 : $0 } }
        // macOS stores names decomposed; folding composes away accents so “résumé” and “resume” meet.
        return Array(text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).lowercased().utf8)
    }

    /// Bit per query word found in `path`.
    func tokenMask(in path: [UInt8]) -> UInt32 {
        var mask: UInt32 = 0
        guard tokens.count > 1 else { return 0 }
        for (index, token) in tokens.enumerated() where Self.find(token, in: path) != nil { mask |= 1 << UInt32(index) }
        return mask
    }

    func score(_ name: [UInt8], parentMask: UInt32) -> (score: Int, isFuzzy: Bool)? {
        guard !query.isEmpty else { return (0, false) }
        // Shorter names are closer matches; the nudge never crosses into another tier.
        let closeness = max(0, 40 - name.count / 2)
        if let first = Self.find(query, in: name) {
            if first == 0 {
                if name.count == query.count || (name[query.count] == 46 && !name[(query.count + 1)...].contains(46)) {
                    return (1000 + closeness, false)
                }
                return (800 + closeness, false)
            }
            return (Self.hasWordStart(query, in: name, from: first) ? 650 + closeness : 500 + closeness, false)
        }
        if tokens.count > 1 {
            var inName = 0
            var mask = parentMask
            var wordStarts = 0
            for (index, token) in tokens.enumerated() {
                guard let at = Self.find(token, in: name) else { continue }
                inName += 1
                mask |= 1 << UInt32(index)
                if Self.hasWordStart(token, in: name, from: at) { wordStarts += 1 }
            }
            if inName == tokens.count { return (420 + min(wordStarts, 3) * 10 + closeness, false) }
            // At least one word must be in the name, or a matching folder would drag in everything inside it.
            if inName > 0, mask == (1 << UInt32(tokens.count)) - 1 { return (300 + closeness, false) }
        }
        if query.count >= 3, let span = Self.subsequenceSpan(query, in: name), span <= query.count * 4 {
            return (200 - min(span, 100) + closeness, true)
        }
        return nil
    }

    private static func isWordByte(_ byte: UInt8) -> Bool {
        (byte >= 97 && byte <= 122) || (byte >= 48 && byte <= 57) || byte >= 128
    }

    private static func hasWordStart(_ needle: [UInt8], in hay: [UInt8], from first: Int) -> Bool {
        var at: Int? = first
        while let position = at {
            if position == 0 || !isWordByte(hay[position - 1]) { return true }
            at = find(needle, in: hay, from: position + 1)
        }
        return false
    }

    static func find(_ needle: [UInt8], in hay: [UInt8], from start: Int = 0) -> Int? {
        let n = needle.count
        guard n > 0, hay.count - start >= n else { return nil }
        return hay.withUnsafeBufferPointer { h in
            needle.withUnsafeBufferPointer { q in
                let head = q[0]
                var i = start
                let last = h.count - n
                while i <= last {
                    if h[i] == head {
                        var k = 1
                        while k < n && h[i + k] == q[k] { k += 1 }
                        if k == n { return i }
                    }
                    i += 1
                }
                return nil
            }
        }
    }

    private static func subsequenceSpan(_ needle: [UInt8], in hay: [UInt8]) -> Int? {
        var matched = 0
        var start = 0
        for (index, byte) in hay.enumerated() where byte == needle[matched] {
            if matched == 0 { start = index }
            matched += 1
            if matched == needle.count { return index - start + 1 }
        }
        return nil
    }
}
