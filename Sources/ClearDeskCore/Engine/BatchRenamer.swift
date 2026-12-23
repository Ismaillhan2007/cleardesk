import Foundation

/// Plans Finder-style multi-file renames without touching disk.
public enum BatchRenamer {
    public enum Mode: Sendable, Equatable {
        case replace(find: String, with: String)
        case add(text: String, before: Bool)
        case format(base: String, startAt: Int)
    }

    public struct Step: Sendable, Equatable {
        public let source: URL
        public let newName: String

        public init(source: URL, newName: String) {
            self.source = source
            self.newName = newName
        }
    }

    public static func plan(_ items: [FileItem], mode: Mode) -> [Step] {
        items.enumerated().map { index, item in
            let (stem, ext) = UniqueName.split(item.displayName, isDirectory: item.isBrowsable)
            let newStem: String
            switch mode {
            case .replace(let find, let replacement):
                newStem = find.isEmpty ? stem : stem.replacingOccurrences(of: find, with: replacement, options: .caseInsensitive)
            case .add(let text, let before):
                newStem = before ? text + stem : stem + text
            case .format(let base, let startAt):
                newStem = "\(base) \(startAt + index)"
            }
            return Step(source: item.url, newName: UniqueName.join(newStem, ext))
        }
    }
}
