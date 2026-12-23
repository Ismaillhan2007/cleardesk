import AppKit
import ClearDeskCore
import UniformTypeIdentifiers

/// Right-click menus, shared by every file view.
@MainActor
enum FileMenu {
    static func make(for model: BrowserModel) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let items = model.selectedItems
        if items.isEmpty { addBackground(to: menu, model) } else if model.isTrash { addTrash(to: menu, model, items) } else { addItems(to: menu, model, items) }
        return menu
    }

    private static func addItems(to menu: NSMenu, _ model: BrowserModel, _ items: [FileItem]) {
        let services = model.services
        let urls = items.map(\.url)
        let single = items.count == 1 ? items[0] : nil
        let editable = urls.allSatisfy { services.mutationGuard.canModify($0) }

        menu.add("Open") { model.open(items) }
        if let single, single.isBrowsable {
            menu.add("Open in New Tab") { model.openTab(single.url) }
        } else {
            addOpenWith(to: menu, items)
        }
        if let single, single.isPackage {
            menu.add("Show Package Contents") { model.go(to: single.url) }
        }
        if model.isSearching || model.folder == nil, let single {
            menu.add("Show in Enclosing Folder") {
                model.go(to: single.url.deletingLastPathComponent())
                model.selection = [single.id]
            }
        }
        menu.addItem(.separator())
        menu.add("Move to Trash", enabled: editable) { services.trash(urls) }
        menu.addItem(.separator())
        menu.add("Get Info") { services.preferences.showInspector = true }
        menu.add(items.count == 1 ? "Rename" : "Rename \(items.count) Items…", enabled: editable) { model.beginRename() }
        menu.add("Duplicate") { model.duplicateSelection() }
        menu.add("Make Link", enabled: single != nil) { model.makeLink() }
        if items.count > 1 { menu.add("New Folder with Selection (\(items.count) Items)", enabled: editable) { model.newFolderWithSelection() } }
        menu.add(single.map { "Compress “\($0.displayName)”" } ?? "Compress \(items.count) Items") { model.compressSelection() }
        if let single, single.url.pathExtension.lowercased() == "zip" { menu.add("Expand Here") { model.expand(single.url) } }
        menu.add("Quick Look") { model.quickLook() }
        menu.addItem(.separator())
        menu.add("Copy") { model.copySelection() }
        menu.add("Copy as Pathname") { model.copyPaths() }
        menu.addItem(NSSharingServicePicker(items: urls).standardShareMenuItem)
        menu.addItem(.separator())

        let tags = NSMenu()
        for tag in FinderTag.allCases {
            let on = items.allSatisfy { $0.tags.contains(tag.rawValue) }
            tags.add(tag.rawValue, checked: on) {
                for item in items {
                    let others = item.tags.filter { $0 != tag.rawValue }
                    services.setTags(on ? others : others + [tag.rawValue], on: [item.url])
                }
            }
        }
        menu.addSubmenu("Tags", tags)

        let locked = items.allSatisfy(\.isLocked)
        menu.add(locked ? "Unlock" : "Lock", enabled: editable) { services.setLocked(!locked, on: urls) }
        if let single, single.isBrowsable {
            let isFavorite = services.favorites.contains { $0.path == single.id }
            menu.add(isFavorite ? "Remove from Sidebar" : "Add to Sidebar") {
                if isFavorite { services.removeFavorite(single.url) } else { services.addFavorite(single.url) }
            }
        }

        if urls.allSatisfy({ services.desk.isOnDesktop($0) }) {
            menu.addItem(.separator())
            menu.add("Move to Vault") { services.desk.moveToVault(urls) }
            if let single { menu.add(services.desk.isPinned(single.url) ? "Unpin from Desktop" : "Pin to Desktop") { services.desk.togglePin(single.url) } }
        } else if urls.allSatisfy({ services.desk.isInVault($0) }) {
            menu.addItem(.separator())
            menu.add("Restore to Desktop") { services.desk.restoreToDesktop(urls) }
        }
        menu.addItem(.separator())
        menu.add("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting(urls) }
        if let single, single.isBrowsable {
            menu.add("Open in Terminal") {
                NSWorkspace.shared.open(
                    [single.url],
                    withApplicationAt: URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app"),
                    configuration: NSWorkspace.OpenConfiguration(),
                    completionHandler: nil
                )
            }
        }
    }

    private static func addOpenWith(to menu: NSMenu, _ items: [FileItem]) {
        guard let first = items.first else { return }
        let urls = items.map(\.url)
        let submenu = NSMenu()
        let preferred = NSWorkspace.shared.urlForApplication(toOpen: first.url)
        var apps = NSWorkspace.shared.urlsForApplications(toOpen: first.url).filter { $0 != preferred }
        if let preferred { apps.insert(preferred, at: 0) }
        for app in apps.prefix(15) {
            let name = FileManager.default.displayName(atPath: app.path)
            submenu.add(app == preferred ? "\(name) (default)" : name) { open(urls, with: app) }
        }
        if !apps.isEmpty { submenu.addItem(.separator()) }
        submenu.add("Other…") {
            let panel = NSOpenPanel()
            panel.directoryURL = URL(fileURLWithPath: "/Applications")
            panel.allowedContentTypes = [.application]
            if panel.runModal() == .OK, let app = panel.url { open(urls, with: app) }
        }
        menu.addSubmenu("Open With", submenu)
    }

    private static func open(_ urls: [URL], with app: URL) {
        NSWorkspace.shared.open(urls, withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
    }

    private static func addTrash(to menu: NSMenu, _ model: BrowserModel, _ items: [FileItem]) {
        let urls = items.map(\.url)
        menu.add("Put Back") { model.services.putBack(urls) }
        menu.add("Quick Look") { model.quickLook() }
        menu.add("Get Info") { model.services.preferences.showInspector = true }
        menu.addItem(.separator())
        menu.add("Delete Immediately…") { model.services.deletePermanently(urls) }
        menu.add("Empty Trash…") { model.services.emptyTrash() }
    }

    private static func addBackground(to menu: NSMenu, _ model: BrowserModel) {
        if model.isTrash {
            menu.add("Empty Trash…", enabled: !model.items.isEmpty) { model.services.emptyTrash() }
            return
        }
        menu.add("New Folder") { model.newFolder() }
        let files = NSMenu()
        for template in FileTemplate.all { files.add(template.title) { model.newFile(template) } }
        menu.addSubmenu("New File", files)
        menu.add("Paste", enabled: model.canPaste) { model.paste() }
        menu.addItem(.separator())

        let sort = NSMenu()
        for key in SortKey.allCases { sort.add(key.rawValue, checked: model.settings.sort.key == key) { model.sort(by: key) } }
        sort.addItem(.separator())
        sort.add("Folders on Top", checked: model.settings.sort.foldersFirst) { model.settings.sort.foldersFirst.toggle() }
        menu.addSubmenu("Sort By", sort)
        let group = NSMenu()
        for key in GroupKey.allCases { group.add(key.rawValue, checked: model.settings.group == key) { model.settings.group = key } }
        menu.addSubmenu("Group By", group)
        let view = NSMenu()
        for mode in ViewMode.allCases { view.add("as \(mode.rawValue)", checked: model.settings.mode == mode) { model.settings.mode = mode } }
        menu.addSubmenu("View", view)
        if let folder = model.folder {
            menu.addItem(.separator())
            menu.add("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
        }
    }
}
