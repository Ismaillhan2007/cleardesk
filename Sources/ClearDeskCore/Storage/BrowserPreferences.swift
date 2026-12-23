import Foundation

public enum ViewMode: String, Codable, Sendable, CaseIterable {
    case icons = "Icons"
    case list = "List"
    case columns = "Columns"
    case gallery = "Gallery"
}

public struct FolderViewSettings: Codable, Hashable, Sendable {
    public var mode: ViewMode
    public var sort: FileSortOrder
    public var group: GroupKey

    public init(mode: ViewMode = .icons, sort: FileSortOrder = FileSortOrder(), group: GroupKey = .none) {
        self.mode = mode
        self.sort = sort
        self.group = group
    }
}

/// Everything the browser remembers between launches. Missing keys fall back, so older files keep loading.
public struct BrowserPreferences: Codable, Equatable, Sendable {
    public var favorites: [String]?
    public var defaultView = FolderViewSettings()
    public var perFolderView: [String: FolderViewSettings] = [:]
    public var showHiddenFiles = false
    public var showPathBar = true
    public var showStatusBar = true
    public var showInspector = false
    public var iconSize: Double = 64
    /// Trash path → original path, for “Put Back”.
    public private(set) var trashOrigins: [String: String] = [:]
    /// Trash path → file number, so a different item that later gets the same name isn't mistaken for this one.
    private var trashFileNumbers: [String: UInt64] = [:]

    public init() {}

    public mutating func rememberTrashed(_ inTrash: URL, from original: URL) {
        trashOrigins[inTrash.path] = original.path
        trashFileNumbers[inTrash.path] = Self.fileNumber(inTrash)
    }

    public mutating func forgetTrashed(_ inTrash: URL) {
        trashOrigins[inTrash.path] = nil
        trashFileNumbers[inTrash.path] = nil
    }

    /// Where to put this item back, or nil if ClearDesk didn't trash it.
    public func trashOrigin(of inTrash: URL) -> URL? {
        guard let origin = trashOrigins[inTrash.path] else { return nil }
        if let known = trashFileNumbers[inTrash.path], known != Self.fileNumber(inTrash) { return nil }
        return URL(fileURLWithPath: origin)
    }

    private static func fileNumber(_ url: URL) -> UInt64? {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.systemFileNumber] as? NSNumber)?.uint64Value
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let base = BrowserPreferences()
        favorites = try? c.decodeIfPresent([String].self, forKey: .favorites)
        defaultView = (try? c.decodeIfPresent(FolderViewSettings.self, forKey: .defaultView)) ?? base.defaultView
        perFolderView = (try? c.decodeIfPresent([String: FolderViewSettings].self, forKey: .perFolderView)) ?? [:]
        showHiddenFiles = (try? c.decodeIfPresent(Bool.self, forKey: .showHiddenFiles)) ?? base.showHiddenFiles
        showPathBar = (try? c.decodeIfPresent(Bool.self, forKey: .showPathBar)) ?? base.showPathBar
        showStatusBar = (try? c.decodeIfPresent(Bool.self, forKey: .showStatusBar)) ?? base.showStatusBar
        showInspector = (try? c.decodeIfPresent(Bool.self, forKey: .showInspector)) ?? base.showInspector
        iconSize = (try? c.decodeIfPresent(Double.self, forKey: .iconSize)) ?? base.iconSize
        trashOrigins = (try? c.decodeIfPresent([String: String].self, forKey: .trashOrigins)) ?? [:]
        trashFileNumbers = (try? c.decodeIfPresent([String: UInt64].self, forKey: .trashFileNumbers)) ?? [:]
    }
}

/// Owner-only (0600) JSON store.
public final class PreferencesStore: Sendable {
    private let fileURL: URL

    public init(stateDirectory: URL) throws {
        try PathGuard.ensureSecureDirectory(stateDirectory)
        fileURL = stateDirectory.appendingPathComponent("browser.json")
    }

    public func load() -> BrowserPreferences {
        guard let data = try? Data(contentsOf: fileURL) else { return BrowserPreferences() }
        return (try? JSONDecoder().decode(BrowserPreferences.self, from: data)) ?? BrowserPreferences()
    }

    public func save(_ preferences: BrowserPreferences) throws {
        try PathGuard.writeSecureFile(JSONEncoder().encode(preferences), to: fileURL)
    }
}
