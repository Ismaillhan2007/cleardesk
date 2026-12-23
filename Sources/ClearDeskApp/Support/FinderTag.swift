import AppKit

/// The seven standard macOS tags.
enum FinderTag: String, CaseIterable, Identifiable {
    case red = "Red", orange = "Orange", yellow = "Yellow", green = "Green", blue = "Blue", purple = "Purple", gray = "Gray"

    var id: String { rawValue }

    var color: NSColor {
        switch self {
        case .red: return .systemRed
        case .orange: return .systemOrange
        case .yellow: return .systemYellow
        case .green: return .systemGreen
        case .blue: return .systemBlue
        case .purple: return .systemPurple
        case .gray: return .systemGray
        }
    }

    /// Small coloured dots for a list of tag names; custom tags without a known colour are grey.
    static func dots(_ names: [String]) -> NSAttributedString {
        let text = NSMutableAttributedString()
        for name in names.prefix(3) {
            text.append(NSAttributedString(string: "●", attributes: [
                .foregroundColor: FinderTag(rawValue: name)?.color ?? .tertiaryLabelColor,
                .font: NSFont.systemFont(ofSize: 9)
            ]))
        }
        return text
    }
}
