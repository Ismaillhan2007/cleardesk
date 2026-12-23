import AppKit

/// Label that turns into an editor for inline renaming.
final class NameField: NSTextField, NSTextFieldDelegate {
    private var onCommit: ((String) -> Void)?
    private var onCancel: (() -> Void)?
    private var original = ""
    /// Lets the owning cell restore its selection colours.
    var onEnd: (() -> Void)?

    static func make() -> NameField {
        let field = NameField(frame: .zero)
        field.isEditable = false
        field.isSelectable = false
        field.isBordered = false
        field.drawsBackground = false
        field.lineBreakMode = .byTruncatingMiddle
        field.delegate = field
        field.translatesAutoresizingMaskIntoConstraints = false
        return field
    }

    var isRenaming: Bool { onCommit != nil }

    func beginRename(selectingStem stemLength: Int, commit: @escaping (String) -> Void, cancel: @escaping () -> Void) {
        guard !isRenaming, let window else { return }
        original = stringValue
        onCommit = commit
        onCancel = cancel
        isEditable = true
        isSelectable = true
        drawsBackground = true
        backgroundColor = .textBackgroundColor
        textColor = .labelColor
        window.makeFirstResponder(self)
        // Like Finder, preselect the name but not its extension.
        currentEditor()?.selectedRange = NSRange(location: 0, length: stemLength)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            finish(committing: false)
            return true
        }
        if selector == #selector(NSResponder.insertNewline(_:)) {
            finish(committing: true)
            return true
        }
        return false
    }

    /// Clicking elsewhere also saves, as in Finder.
    func controlTextDidEndEditing(_ notification: Notification) { finish(committing: true) }

    private func finish(committing: Bool) {
        guard let commit = onCommit, let cancel = onCancel else { return }
        // Cleared first: giving up focus below ends editing again and would re-enter.
        onCommit = nil
        onCancel = nil
        let name = stringValue
        if !committing { stringValue = original }
        isEditable = false
        isSelectable = false
        drawsBackground = false
        if let editor = currentEditor(), window?.firstResponder === editor { window?.makeFirstResponder(enclosingFileView) }
        onEnd?()
        if committing { commit(name) } else { cancel() }
    }

    private var enclosingFileView: NSView? {
        var view = superview
        while let current = view {
            if current is NSCollectionView || current is NSTableView { return current }
            view = current.superview
        }
        return nil
    }
}
