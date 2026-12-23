import AppKit
import ClearDeskCore
import SwiftUI

private struct BrowserKey: FocusedValueKey {
    typealias Value = BrowserModel
}

extension FocusedValues {
    var browser: BrowserModel? {
        get { self[BrowserKey.self] }
        set { self[BrowserKey.self] = newValue }
    }
}

/// While a name or search is being typed, file shortcuts must act on the text, not the files.
@MainActor
enum TextEditing {
    static var active: NSTextView? { NSApp.keyWindow?.firstResponder as? NSTextView }
}

struct BrowserCommands: Commands {
    let services: AppServices
    @FocusedValue(\.browser) private var browser

    private var hasSelection: Bool { browser?.selection.isEmpty == false }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Window") { services.openWindow?(.at(services.home)) }
                .keyboardShortcut("n")
            Button("New Tab") { browser?.openTab(browser?.folder ?? services.home) }
                .keyboardShortcut("t")
                .disabled(browser == nil)
            Divider()
            Button("New Folder") { browser?.newFolder() }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(browser == nil)
            Button("New Folder with Selection") { browser?.newFolderWithSelection() }
                .keyboardShortcut("n", modifiers: [.command, .control])
                .disabled(!hasSelection)
            Button("New Text File") { browser?.newFile(FileTemplate.all[0]) }
                .keyboardShortcut("n", modifiers: [.command, .option])
                .disabled(browser == nil)
            Menu("New File") {
                ForEach(FileTemplate.all) { template in Button(template.title) { browser?.newFile(template) } }
            }
            .disabled(browser == nil)
            Divider()
            Button("Open") { if let browser { browser.open(browser.selectedItems) } }
                .keyboardShortcut("o")
                .disabled(!hasSelection)
            Button("Get Info") { services.preferences.showInspector.toggle() }
                .keyboardShortcut("i")
            Button("Rename") { browser?.beginRename() }
                .disabled(!hasSelection)
            Button("Duplicate") { browser?.duplicateSelection() }
                .keyboardShortcut("d")
                .disabled(!hasSelection)
            Button("Compress") { browser?.compressSelection() }
                .disabled(!hasSelection)
            Button("Quick Look") { browser?.quickLook() }
                .keyboardShortcut("y")
                .disabled(!hasSelection)
            Divider()
            Button("Move to Trash") {
                if let text = TextEditing.active { text.deleteToBeginningOfLine(nil) } else { browser?.trashSelection() }
            }
            .keyboardShortcut(.delete)
            .disabled(!hasSelection)
            Button("Empty Trash…") { services.emptyTrash() }
                .keyboardShortcut(.delete, modifiers: [.command, .shift])
        }

        CommandGroup(replacing: .undoRedo) {
            Button(services.undoTitle.map { "Undo \($0)" } ?? "Undo") {
                if let text = TextEditing.active { text.undoManager?.undo() } else { services.undo() }
            }
            .keyboardShortcut("z")
            Button(services.redoTitle.map { "Redo \($0)" } ?? "Redo") {
                if let text = TextEditing.active { text.undoManager?.redo() } else { services.redo() }
            }
            .keyboardShortcut("z", modifiers: [.command, .shift])
        }

        CommandGroup(after: .pasteboard) {
            Button("Move Item Here") { browser?.paste(moving: true) }
                .keyboardShortcut("v", modifiers: [.command, .option])
                .disabled(browser == nil)
            Button("Copy as Pathname") { browser?.copyPaths() }
                .keyboardShortcut("c", modifiers: [.command, .option])
                .disabled(!hasSelection)
        }

        CommandGroup(before: .toolbar) {
            ForEach(Array(ViewMode.allCases.enumerated()), id: \.element) { index, mode in
                Button("as \(mode.rawValue)") { browser?.settings.mode = mode }
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")))
                    .disabled(browser == nil)
            }
            Button("Use as Default View") { browser?.useAsDefault() }
                .disabled(browser == nil)
            Divider()
            Button(services.preferences.showHiddenFiles ? "Hide Hidden Files" : "Show Hidden Files") {
                services.preferences.showHiddenFiles.toggle()
            }
            .keyboardShortcut(".", modifiers: [.command, .shift])
            Button(services.preferences.showPathBar ? "Hide Path Bar" : "Show Path Bar") { services.preferences.showPathBar.toggle() }
                .keyboardShortcut("p", modifiers: [.command, .option])
            Button(services.preferences.showStatusBar ? "Hide Status Bar" : "Show Status Bar") { services.preferences.showStatusBar.toggle() }
                .keyboardShortcut("/")
            Divider()
        }

        CommandMenu("Go") {
            Button("Back") { browser?.goBack() }
                .keyboardShortcut("[")
                .disabled(browser?.history.canGoBack != true)
            Button("Forward") { browser?.goForward() }
                .keyboardShortcut("]")
                .disabled(browser?.history.canGoForward != true)
            Button("Enclosing Folder") { browser?.goUp() }
                .disabled(browser?.folder == nil)
            Divider()
            place("Recents", "f", .recents)
            place("Documents", "o", .at(services.home.appendingPathComponent("Documents")))
            place("Desktop", "d", .at(services.home.appendingPathComponent("Desktop")))
            Button("Downloads") { browser?.go(to: services.home.appendingPathComponent("Downloads")) }
                .keyboardShortcut("l", modifiers: [.command, .option])
            place("Home", "h", .at(services.home))
            place("Computer", "c", .at(URL(fileURLWithPath: "/")))
            place("iCloud Drive", "i", .at(services.iCloudFolder))
            place("Applications", "a", .at(URL(fileURLWithPath: "/Applications")))
            place("Utilities", "u", .at(URL(fileURLWithPath: "/System/Applications/Utilities")))
            Divider()
            Button("Go to Folder…") { browser?.sheet = .goToFolder }
                .keyboardShortcut("g", modifiers: [.command, .shift])
                .disabled(browser == nil)
            Button("Connect to Server…") { browser?.sheet = .connectToServer }
                .keyboardShortcut("k")
                .disabled(browser == nil)
        }
    }

    private func place(_ title: String, _ key: Character, _ location: BrowserLocation) -> some View {
        Button(title) { browser?.go(to: location) }
            .keyboardShortcut(KeyEquivalent(key), modifiers: [.command, .shift])
            .disabled(browser == nil)
    }
}
