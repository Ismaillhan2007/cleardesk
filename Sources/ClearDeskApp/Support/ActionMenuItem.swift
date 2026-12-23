import AppKit

/// Menu item that runs a closure.
final class ActionMenuItem: NSMenuItem {
    private var handler: () -> Void = {}

    convenience init(_ title: String, symbol: String? = nil, enabled: Bool = true, checked: Bool = false, _ handler: @escaping () -> Void) {
        self.init(title: title, action: #selector(run), keyEquivalent: "")
        self.handler = handler
        target = self
        isEnabled = enabled
        state = checked ? .on : .off
        if let symbol { image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
    }

    @objc private func run() { handler() }
}

extension NSMenu {
    func add(_ title: String, symbol: String? = nil, enabled: Bool = true, checked: Bool = false, _ handler: @escaping () -> Void) {
        addItem(ActionMenuItem(title, symbol: symbol, enabled: enabled, checked: checked, handler))
    }

    func addSubmenu(_ title: String, _ submenu: NSMenu) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = submenu
        submenu.autoenablesItems = false
        addItem(item)
    }
}
