import Foundation

public enum SortKey: String, Codable, Sendable, CaseIterable {
    case name = "Name"
    case kind = "Kind"
    case dateModified = "Date Modified"
    case dateCreated = "Date Created"
    case dateAdded = "Date Added"
    case size = "Size"
    case tags = "Tags"
}

public struct FileSortOrder: Codable, Hashable, Sendable {
    public var key: SortKey
    public var ascending: Bool
    public var foldersFirst: Bool

    public init(key: SortKey = .name, ascending: Bool = true, foldersFirst: Bool = true) {
        self.key = key
        self.ascending = ascending
        self.foldersFirst = foldersFirst
    }

    public func sorted(_ items: [FileItem]) -> [FileItem] {
        items.sorted { lhs, rhs in
            if foldersFirst, lhs.isBrowsable != rhs.isBrowsable { return lhs.isBrowsable }
            let primary = compare(lhs, rhs)
            if primary != .orderedSame { return primary == (ascending ? .orderedAscending : .orderedDescending) }
            // Ties always read A→Z, whichever way the main column points.
            let byName = lhs.name.localizedStandardCompare(rhs.name)
            return byName == .orderedSame ? lhs.id < rhs.id : byName == .orderedAscending
        }
    }

    private func compare(_ lhs: FileItem, _ rhs: FileItem) -> ComparisonResult {
        func order<T: Comparable>(_ a: T, _ b: T) -> ComparisonResult {
            a == b ? .orderedSame : (a < b ? .orderedAscending : .orderedDescending)
        }
        switch key {
        case .name: return lhs.name.localizedStandardCompare(rhs.name)
        case .kind: return lhs.kindDescription.localizedStandardCompare(rhs.kindDescription)
        case .dateModified: return order(lhs.modifiedAt, rhs.modifiedAt)
        case .dateCreated: return order(lhs.createdAt, rhs.createdAt)
        case .dateAdded: return order(lhs.addedAt, rhs.addedAt)
        case .size: return order(lhs.isBrowsable ? -1 : lhs.byteSize, rhs.isBrowsable ? -1 : rhs.byteSize)
        case .tags: return lhs.tags.joined(separator: ",").localizedStandardCompare(rhs.tags.joined(separator: ","))
        }
    }
}

public enum GroupKey: String, Codable, Sendable, CaseIterable {
    case none = "None"
    case kind = "Kind"
    case dateModified = "Date Modified"
    case size = "Size"
    case tags = "Tags"
}

public struct FileGroup: Identifiable, Hashable, Sendable {
    public let title: String
    public let items: [FileItem]
    public var id: String { title }

    public init(title: String = "", items: [FileItem]) {
        self.title = title
        self.items = items
    }
}

public enum FileGrouping {
    /// Splits already-sorted items into titled groups, keeping their order inside each group.
    public static func group(
        _ items: [FileItem],
        by key: GroupKey,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [FileGroup] {
        guard key != .none, !items.isEmpty else { return [FileGroup(title: "", items: items)] }
        var buckets: [String: (rank: Int, items: [FileItem])] = [:]
        for item in items {
            let (rank, title) = bucket(for: item, key: key, now: now, calendar: calendar)
            buckets[title, default: (rank, [])].items.append(item)
        }
        return buckets
            .sorted { $0.value.rank != $1.value.rank ? $0.value.rank < $1.value.rank : $0.key.localizedStandardCompare($1.key) == .orderedAscending }
            .map { FileGroup(title: $0.key, items: $0.value.items) }
    }

    private static func bucket(for item: FileItem, key: GroupKey, now: Date, calendar: Calendar) -> (Int, String) {
        switch key {
        case .none:
            return (0, "")
        case .kind:
            if item.isBrowsable { return (0, "Folders") }
            return (1, item.kindDescription.isEmpty ? "Other" : item.kindDescription)
        case .tags:
            return item.tags.first.map { (0, $0) } ?? (1, "No Tags")
        case .size:
            if item.isBrowsable { return (0, "Folders") }
            switch item.byteSize {
            case 1_000_000_000...: return (1, "Over 1 GB")
            case 100_000_000...: return (2, "100 MB to 1 GB")
            case 1_000_000...: return (3, "1 MB to 100 MB")
            default: return (4, "Under 1 MB")
            }
        case .dateModified:
            let today = calendar.startOfDay(for: now)
            let day = calendar.startOfDay(for: item.modifiedAt)
            let age = calendar.dateComponents([.day], from: day, to: today).day ?? 0
            switch age {
            case ...0: return (0, "Today")
            case 1: return (1, "Yesterday")
            case 2...7: return (2, "Previous 7 Days")
            case 8...30: return (3, "Previous 30 Days")
            default:
                let year = calendar.component(.year, from: item.modifiedAt)
                return (10_000 - year, String(year))
            }
        }
    }
}
