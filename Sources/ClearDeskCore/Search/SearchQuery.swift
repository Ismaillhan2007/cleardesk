import Foundation

/// Parses what the user types: free text plus optional filters such as `kind:pdf size:>10mb date:week`.
public struct SearchQuery: Equatable, Sendable {
    public enum Kind: String, Sendable, CaseIterable {
        case folder, image, document, pdf, video, audio, archive, code, app
    }

    public var text = ""
    public var kind: Kind?
    public var fileExtension: String?
    public var minimumSize: Int64?
    public var maximumSize: Int64?
    public var modifiedAfter: Date?

    public var hasFilters: Bool {
        kind != nil || fileExtension != nil || minimumSize != nil || maximumSize != nil || modifiedAfter != nil
    }
    public var isEmpty: Bool { text.isEmpty && !hasFilters }

    public init(_ typed: String, now: Date = Date(), calendar: Calendar = .current) {
        var words: [String] = []
        for word in typed.split(whereSeparator: \.isWhitespace).map(String.init) {
            // Anything that isn't a complete, valid filter stays ordinary text, so “12:30 notes” still works.
            if !apply(filter: word, now: now, calendar: calendar) { words.append(word) }
        }
        text = words.joined(separator: " ")
    }

    private mutating func apply(filter word: String, now: Date, calendar: Calendar) -> Bool {
        guard let colon = word.firstIndex(of: ":") else { return false }
        let value = word[word.index(after: colon)...].lowercased()
        guard !value.isEmpty else { return false }
        switch word[..<colon].lowercased() {
        case "kind", "type":
            let aliases = ["folders": "folder", "images": "image", "photo": "image", "doc": "document", "documents": "document",
                           "movie": "video", "videos": "video", "music": "audio", "zip": "archive", "application": "app", "apps": "app"]
            guard let match = Kind(rawValue: aliases[value] ?? value) else { return false }
            kind = match
        case "ext":
            fileExtension = value.hasPrefix(".") ? String(value.dropFirst()) : value
        case "size":
            guard let comparison = value.first, comparison == ">" || comparison == "<",
                  let bytes = Self.bytes(String(value.dropFirst())) else { return false }
            if comparison == ">" { minimumSize = bytes } else { maximumSize = bytes }
        case "date":
            let today = calendar.startOfDay(for: now)
            let days: Int
            switch value {
            case "today": days = 0
            case "yesterday": days = 1
            case "week": days = 7
            case "month": days = 30
            case "year": days = 365
            default: return false
            }
            modifiedAfter = calendar.date(byAdding: .day, value: -days, to: today)
        default:
            return false
        }
        return true
    }

    private static func bytes(_ text: String) -> Int64? {
        let units: [(String, Double)] = [("gb", 1e9), ("mb", 1e6), ("kb", 1e3), ("g", 1e9), ("m", 1e6), ("k", 1e3), ("b", 1), ("", 1)]
        for (suffix, scale) in units where text.hasSuffix(suffix) {
            guard let number = Double(text.dropLast(suffix.count)), number >= 0, number * scale < 1e18 else { return nil }
            return Int64(number * scale)
        }
        return nil
    }

    static let extensions: [Kind: Set<String>] = [
        .image: ["png", "jpg", "jpeg", "heic", "webp", "gif", "tif", "tiff", "svg", "bmp", "raw", "cr2", "nef", "psd", "icns"],
        .document: ["doc", "docx", "pages", "numbers", "key", "keynote", "md", "txt", "rtf", "rtfd", "pdf", "xls", "xlsx", "csv", "ppt", "pptx", "odt", "epub"],
        .pdf: ["pdf"],
        .video: ["mp4", "mov", "m4v", "mkv", "avi", "webm"],
        .audio: ["mp3", "m4a", "wav", "aiff", "flac", "aac", "ogg"],
        .archive: ["zip", "tar", "gz", "tgz", "bz2", "xz", "7z", "rar", "dmg", "pkg"],
        .code: ["swift", "py", "js", "ts", "tsx", "jsx", "c", "h", "cpp", "hpp", "m", "java", "kt", "go", "rs", "rb", "php", "sh", "html", "css", "json", "yml", "yaml", "sql"],
        .app: ["app"]
    ]

    public func accepts(name: String, isFolder: Bool, size: Int64, modifiedAt: Date) -> Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        if let kind {
            if kind == .folder {
                guard isFolder else { return false }
            } else {
                guard !isFolder, Self.extensions[kind]?.contains(ext) == true else { return false }
            }
        }
        if let fileExtension, ext != fileExtension { return false }
        if let minimumSize, isFolder || size < minimumSize { return false }
        if let maximumSize, isFolder || size > maximumSize { return false }
        if let modifiedAfter, modifiedAt < modifiedAfter { return false }
        return true
    }
}

/// Builds Spotlight queries, used for text *inside* files, tags, and recents.
public enum SpotlightQuery {
    public static func contents(_ text: String) -> String { "kMDItemTextContent == \"\(escape(text))\"cd" }
    public static func tag(_ name: String) -> String { "kMDItemUserTags == \"\(escape(name))\"" }
    public static let recents = "kMDItemLastUsedDate >= $time.today(-30) && kMDItemContentTypeTree != \"public.folder\" && kMDItemContentTypeTree != \"com.apple.application\""

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "*", with: "\\*")
    }
}
