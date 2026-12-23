import Foundation

/// Somewhere a browser window can be: a real folder, or a virtual list.
public enum BrowserLocation: Hashable, Codable, Sendable {
    case folder(URL)
    case recents
    case tag(String)
    case deskOverview
    case deskKind(DeskItemKind)

    /// Always build folder locations with this: it settles trailing slashes, so equal folders compare equal.
    public static func at(_ url: URL) -> BrowserLocation {
        .folder(URL(fileURLWithPath: url.standardizedFileURL.path, isDirectory: true))
    }

    public var folderURL: URL? {
        if case .folder(let url) = self { return url }
        return nil
    }

    public var title: String {
        switch self {
        case .folder(let url):
            return url.path == "/" ? "Computer" : FileManager.default.displayName(atPath: url.path)
        case .recents: return "Recents"
        case .tag(let name): return name
        case .deskOverview: return "Desktop & Vault"
        case .deskKind(let kind):
            switch kind {
            case .folder: return "Desk Folders"
            case .document: return "Desk Documents"
            case .image: return "Desk Images"
            case .other: return "Other"
            }
        }
    }
}

/// Back / forward stack, one per window.
public struct NavigationHistory: Sendable, Equatable {
    public private(set) var current: BrowserLocation
    public private(set) var backStack: [BrowserLocation] = []
    public private(set) var forwardStack: [BrowserLocation] = []

    public init(start: BrowserLocation) {
        current = start
    }

    public var canGoBack: Bool { !backStack.isEmpty }
    public var canGoForward: Bool { !forwardStack.isEmpty }

    public mutating func visit(_ location: BrowserLocation) {
        guard location != current else { return }
        backStack.append(current)
        forwardStack.removeAll()
        current = location
    }

    public mutating func goBack() {
        guard let previous = backStack.popLast() else { return }
        forwardStack.append(current)
        current = previous
    }

    public mutating func goForward() {
        guard let next = forwardStack.popLast() else { return }
        backStack.append(current)
        current = next
    }

    /// Swaps the current entry without adding history, e.g. when the open folder was renamed or removed.
    public mutating func replaceCurrent(with location: BrowserLocation) {
        current = location
    }
}

public enum PathTrail {
    /// Every folder from the volume root down to `url`, for the path bar.
    public static func components(of url: URL) -> [URL] {
        var trail: [URL] = []
        var cursor = url.standardizedFileURL
        while cursor.path != "/" {
            trail.append(cursor)
            cursor = cursor.deletingLastPathComponent().standardizedFileURL
        }
        trail.append(URL(fileURLWithPath: "/"))
        return trail.reversed()
    }

    /// Resolves “Go to Folder” input: `~`, `~/x`, absolute, or relative to the open folder.
    public static func resolve(_ typed: String, relativeTo folder: URL?, home: URL) -> URL? {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if text == "~" { return home.standardizedFileURL }
        if text.hasPrefix("~/") { return home.appendingPathComponent(String(text.dropFirst(2))).standardizedFileURL }
        if text.hasPrefix("/") { return URL(fileURLWithPath: text).standardizedFileURL }
        return folder?.appendingPathComponent(text).standardizedFileURL
    }
}
