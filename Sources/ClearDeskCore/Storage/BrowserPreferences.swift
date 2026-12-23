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
    public var trashOrigins: [String: String] = [:]

    public init() {}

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
