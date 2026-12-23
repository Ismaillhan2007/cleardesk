import AppKit
import ClearDeskCore

/// Keyboard behaviour shared by the icon and list views.
@MainActor
final class FileKeys {
    private var typed = ""
    private var lastTyped: TimeInterval = 0

    /// Returns true if the key was used.
    func handle(_ event: NSEvent, model: BrowserModel, items: [FileItem], select: (FileItem) -> Void) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        switch (event.keyCode, flags) {
        case (49, []) where !(isTypingAhead(event)): // Space
            model.quickLook()
            return true
        case (36, []), (76, []): // Return, Enter
            model.beginRename()
            return true
        case (125, .command): // ⌘↓
            model.open(model.selectedItems)
            return true
        case (126, .command): // ⌘↑
            model.goUp()
            return true
        case (51, .command): // ⌘⌫
            model.trashSelection()
            return true
        case (53, []): // Esc
            guard !model.selection.isEmpty else { return false }
            model.selection = []
            return true
        default:
            return typeSelect(event, flags: flags, items: items, select: select)
        }
    }

    private func isTypingAhead(_ event: NSEvent) -> Bool { !typed.isEmpty && event.timestamp - lastTyped < 1 }

    /// Typing jumps to the first name that starts with what was typed.
    private func typeSelect(_ event: NSEvent, flags: NSEvent.ModifierFlags, items: [FileItem], select: (FileItem) -> Void) -> Bool {
        guard flags.isEmpty || flags == .shift, let characters = event.characters, !characters.isEmpty,
              characters.unicodeScalars.allSatisfy({ $0.value >= 32 && $0.value != 127 && !(0xF700...0xF8FF).contains($0.value) }) else {
            return false
        }
        if !isTypingAhead(event) { typed = "" }
        typed += characters
        lastTyped = event.timestamp
        if let match = items.first(where: { $0.displayName.range(of: typed, options: [.anchored, .caseInsensitive, .diacriticInsensitive]) != nil }) {
            select(match)
        }
        return true
    }
}

/// Opens a folder when a drag hovers over it, as Finder's spring-loaded folders do.
@MainActor
final class SpringLoader {
    private var path: String?
    private var timer: Timer?

    func hover(_ url: URL?, open: @escaping (URL) -> Void) {
        guard url?.path != path else { return }
        cancel()
        guard let url else { return }
        path = url.path
        timer = Timer.scheduledTimer(withTimeInterval: 0.9, repeats: false) { _ in
            MainActor.assumeIsolated { open(url) }
        }
    }

    func cancel() {
        timer?.invalidate()
        timer = nil
        path = nil
    }
}
