import AppKit
import ClearDeskCore
import Observation

/// One browser window: where it is, what it shows, and what is selected.
@MainActor
@Observable
final class BrowserModel {
    @ObservationIgnored let services: AppServices
    private(set) var history: NavigationHistory
    private(set) var items: [FileItem] = []
    private(set) var groups: [FileGroup] = []
    private(set) var loadError: String?
    private(set) var isSearchRunning = false
    /// Folders open in column view, left to right, and what each contains.
    private(set) var columnTrail: [URL] = []
    private(set) var columnItems: [String: [FileItem]] = [:]
    /// Selected paths.
    var selection: Set<String> = [] { didSet { if selection != oldValue { selectionChanged() } } }
    /// Set to start inline renaming; the visible file view picks it up.
    var renamingPath: String?
    var searchText = "" { didSet { if searchText != oldValue { scheduleSearch() } } }
    var searchWholeMac = true { didSet { if searchWholeMac != oldValue { scheduleSearch() } } }
    var sheet: BrowserSheet?

    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var watcher: FolderWatcher?
    @ObservationIgnored private var watchedPaths: [String] = []
    @ObservationIgnored private var localIndex: (path: String, index: FileIndex)?
    @ObservationIgnored private var contentMatches: [FileItem] = []
    @ObservationIgnored private var nameMatches: [FileItem] = []
    /// Folders opened inside list view; watched so their rows stay current.
    @ObservationIgnored private var expandedFolders: Set<String> = []

    init(services: AppServices, start: BrowserLocation) {
        self.services = services
        history = NavigationHistory(start: start)
        columnTrail = start.folderURL.map { [$0] } ?? []
    }

    /// Called when the window appears. SwiftUI may build models it never shows, so `init` must not touch the disk.
    func activate() {
        guard generation == 0 else { return }
        reload()
    }

    // MARK: Location

    var location: BrowserLocation { history.current }
    var folder: URL? { location.folderURL }
    var isSearching: Bool { !SearchQuery(searchText).isEmpty }
    var isTrash: Bool { folder?.path == services.trashFolder.path }
    var title: String { isSearching ? "Searching “\(searchText)”" : location.title }

    /// Where new and pasted items go.
    var targetFolder: URL {
        if settings.mode == .columns, let last = columnTrail.last { return last }
        return folder ?? services.home.appendingPathComponent("Desktop")
    }

    func go(to location: BrowserLocation) {
        searchText = ""
        guard location != history.current else { return }
        history.visit(location)
        locationChanged()
    }

    func go(to url: URL) { go(to: .at(url)) }

    func goBack() { searchText = ""; history.goBack(); locationChanged() }
    func goForward() { searchText = ""; history.goForward(); locationChanged() }

    func goUp() {
        guard let folder, folder.path != "/" else { return }
        go(to: folder.deletingLastPathComponent())
        selection = [folder.path]
    }

    private func locationChanged() {
        selection = []
        renamingPath = nil
        items = []
        groups = []
        columnItems = [:]
        expandedFolders = []
        columnTrail = folder.map { [$0] } ?? []
        loadError = nil
        reload()
    }

    // MARK: Loading

    func reload() {
        generation += 1
        let current = generation
        let location = self.location
        let showHidden = services.preferences.showHiddenFiles
        let trail = columnTrail.dropFirst().map { $0 }
        let desktop = services.home.appendingPathComponent("Desktop")
        let vault = services.home.appendingPathComponent("DesktopVault")
        updateWatcher()

        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { () throws -> [FileItem] in
                switch location {
                case .folder(let url):
                    return try DirectoryLister.list(url, showHidden: showHidden)
                case .recents:
                    return try Spotlight.find(SpotlightQuery.recents, in: FileManager.default.homeDirectoryForCurrentUser)
                case .tag(let name):
                    return try Spotlight.find(SpotlightQuery.tag(name), in: nil)
                case .deskOverview:
                    return try DirectoryLister.list(desktop) + DirectoryLister.list(vault)
                case .deskKind(let kind):
                    return try (DirectoryLister.list(desktop) + DirectoryLister.list(vault)).filter { $0.category == kind }
                }
            }
            var columns: [String: [FileItem]] = [:]
            for url in trail { columns[url.path] = try? DirectoryLister.list(url, showHidden: showHidden) }
            let loadedColumns = columns
            DispatchQueue.main.async {
                guard current == self.generation else { return }
                self.apply(result, columns: loadedColumns)
            }
        }
    }

    private func apply(_ result: Result<[FileItem], Error>, columns: [String: [FileItem]]) {
        switch result {
        case .success(let loaded):
            loadError = nil
            items = loaded
        case .failure(let error):
            items = []
            loadError = error.localizedDescription
        }
        columnItems = columns
        if let folder { columnItems[folder.path] = items }
        if let gone = columnTrail.dropFirst().firstIndex(where: { columnItems[$0.path] == nil }) {
            columnTrail = Array(columnTrail.prefix(gone))
        }
        rebuild()
    }

    /// Re-sorts and re-groups what is already loaded.
    private func rebuild() {
        let view = settings
        if isSearching {
            groups = [FileGroup(title: "Names", items: nameMatches), FileGroup(title: "Found Inside Files", items: contentMatches)]
                .filter { !$0.items.isEmpty }
        } else if location == .deskOverview {
            let sorted = view.sort.sorted(items)
            groups = [
                FileGroup(title: "On Desktop", items: sorted.filter { services.desk.isOnDesktop($0.url) }),
                FileGroup(title: "In Vault", items: sorted.filter { !services.desk.isOnDesktop($0.url) })
            ].filter { !$0.items.isEmpty }
        } else if location == .recents {
            groups = FileGrouping.group(items.sorted { $0.modifiedAt > $1.modifiedAt }, by: view.group)
        } else {
            groups = FileGrouping.group(view.sort.sorted(items), by: view.mode == .columns ? .none : view.group)
        }
    }

    private func updateWatcher() {
        let folders = Set(columnTrail.map(\.path)).union(expandedFolders)
        let paths = folders.sorted()
        guard paths != watchedPaths else { return }
        watchedPaths = paths
        guard !paths.isEmpty else { watcher = nil; return }
        watcher = FolderWatcher(roots: paths.map { URL(fileURLWithPath: $0) }) { [weak self] changed in
            // FSEvents also reports deep subfolders; only what is on screen matters.
            let names = Set(changed.map(\.path))
            Task { @MainActor in
                guard let self, !names.isDisjoint(with: self.watchedPaths) || names.contains("/") else { return }
                self.reload()
            }
        }
    }

    func setExpanded(_ url: URL, _ expanded: Bool) {
        if expanded { expandedFolders.insert(url.path) } else { expandedFolders.remove(url.path) }
        updateWatcher()
    }

    // MARK: View settings

    var settings: FolderViewSettings {
        get {
            guard let folder else { return services.preferences.defaultView }
            return services.preferences.perFolderView[folder.path] ?? services.preferences.defaultView
        }
        set {
            if let folder {
                services.preferences.perFolderView[folder.path] = newValue
            } else {
                services.preferences.defaultView = newValue
            }
            if newValue.mode != .columns, columnTrail.count > 1 {
                // Leaving columns lands in the deepest open folder, as in Finder.
                if let last = columnTrail.last {
                    services.preferences.perFolderView[last.path] = newValue
                    go(to: last)
                    return
                }
            }
            rebuild()
        }
    }

    /// Search results and virtual lists have no folder tree, so columns fall back to a list.
    var effectiveMode: ViewMode {
        settings.mode == .columns && (isSearching || folder == nil) ? .list : settings.mode
    }

    func useAsDefault() {
        services.preferences.defaultView = settings
        services.preferences.perFolderView = [:]
    }

    func sort(by key: SortKey) {
        var view = settings
        if view.sort.key == key { view.sort.ascending.toggle() } else {
            view.sort.key = key
            // Dates and sizes are most useful biggest/newest first.
            view.sort.ascending = ![.dateModified, .dateCreated, .dateAdded, .size].contains(key)
        }
        settings = view
    }

    // MARK: Selection

    var visibleItems: [FileItem] { groups.flatMap(\.items) }

    var selectedItems: [FileItem] {
        guard !selection.isEmpty else { return [] }
        var found = visibleItems.filter { selection.contains($0.id) }
        // Column and expanded-list selections live outside the top-level list.
        let missing = selection.subtracting(found.map(\.id)).sorted()
        found += missing.compactMap { FileItem.load(URL(fileURLWithPath: $0)) }
        return found
    }

    var selectedURLs: [URL] { selectedItems.map(\.url) }

    private func selectionChanged() {
        if QuickLook.shared.isVisible { QuickLook.shared.update(selectedURLs) }
    }

    func columnItems(for url: URL) -> [FileItem] { settings.sort.sorted(columnItems[url.path] ?? []) }

    /// A click in one column: selects there and opens a chosen folder in the next column.
    func selectInColumn(_ index: Int, paths: Set<String>) {
        guard index < columnTrail.count else { return }
        var trail = Array(columnTrail.prefix(index + 1))
        if paths.count == 1, let path = paths.first,
           let item = columnItems[trail[index].path]?.first(where: { $0.id == path }), item.isBrowsable {
            let url = URL(fileURLWithPath: path, isDirectory: true)
            trail.append(url)
            if columnItems[path] == nil {
                columnItems[path] = (try? DirectoryLister.list(url, showHidden: services.preferences.showHiddenFiles)) ?? []
            }
        }
        if trail != columnTrail { columnTrail = trail }
        selection = paths
        updateWatcher()
    }

    // MARK: Search

    private func scheduleSearch() {
        searchTask?.cancel()
        let query = SearchQuery(searchText)
        guard !query.isEmpty else {
            nameMatches = []
            contentMatches = []
            isSearchRunning = false
            rebuild()
            return
        }
        isSearchRunning = true
        let scope = searchWholeMac ? nil : folder
        let index = services.index
        let cachedLocal = localIndex
        searchTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }

            let names = await Task.detached(priority: .userInitiated) { () -> (items: [FileItem], local: (path: String, index: FileIndex)?) in
                var source = index
                var local: (path: String, index: FileIndex)?
                if let scope, !index.covers(scope) {
                    // e.g. an external drive: index just this folder, once.
                    if let cachedLocal, cachedLocal.path == scope.path {
                        source = cachedLocal.index
                    } else {
                        source = FileIndex()
                        source.add(root: scope, isCancelled: { false })
                        local = (scope.path, source)
                    }
                }
                return (source.search(query, within: scope, limit: 300).compactMap { FileItem.load($0.url) }, local)
            }.value
            guard !Task.isCancelled, let self else { return }
            if let local = names.local { self.localIndex = local }
            self.nameMatches = names.items
            self.contentMatches = []
            self.rebuild()

            if query.text.count >= 3 {
                let found = await Task.detached(priority: .utility) {
                    (try? Spotlight.find(SpotlightQuery.contents(query.text), in: scope ?? FileManager.default.homeDirectoryForCurrentUser)) ?? []
                }.value
                guard !Task.isCancelled else { return }
                let known = Set(self.nameMatches.map(\.id))
                self.contentMatches = found.filter { !known.contains($0.id) && query.accepts($0) }
                self.rebuild()
            }
            self.isSearchRunning = false
        }
    }

    // MARK: Actions

    func open(_ targets: [FileItem], inNewTab: Bool = false) {
        if targets.count == 1, let only = targets.first, only.isBrowsable {
            let url = only.isSymbolicLink ? only.url.resolvingSymlinksInPath() : only.url
            if inNewTab { openTab(url) } else { go(to: url) }
            return
        }
        for item in targets {
            if item.isBrowsable { openTab(item.url) } else { NSWorkspace.shared.open(item.url) }
        }
    }

    func openTab(_ url: URL) {
        services.pendingTabHost = NSApp.keyWindow
        services.openWindow?(.at(url))
    }

    func newFolder() {
        create { try services.operations.createFolder(in: targetFolder) }
    }

    func newFolderWithSelection() {
        let urls = selectedURLs
        guard let first = urls.first else { return }
        create { try services.operations.createFolder(named: "New Folder With Items", containing: urls, in: first.deletingLastPathComponent()) }
    }

    func newFile(_ template: FileTemplate) {
        create { try services.operations.createFile(named: template.fileName, contents: Data(template.contents.utf8), in: targetFolder) }
    }

    /// Shows the new item straight away and starts renaming it, without waiting for a reload.
    private func create(_ work: () throws -> OperationBatch) {
        searchText = ""
        guard let batch = services.performNow(work),
              case .created(let url)? = batch.changes.first, let item = FileItem.load(url) else { return }
        let parent = url.deletingLastPathComponent().path
        let moved = Set(batch.changes.compactMap { change -> String? in
            if case .moved(let from, _) = change { return from.path }
            return nil
        })
        if parent == folder?.path, !items.contains(where: { $0.id == item.id }) {
            items = items.filter { !moved.contains($0.id) } + [item]
            columnItems[parent] = items
            rebuild()
        } else if columnItems[parent] != nil {
            columnItems[parent] = (columnItems[parent] ?? []).filter { !moved.contains($0.id) && $0.id != item.id } + [item]
        }
        selection = [item.id]
        renamingPath = item.id
    }

    func beginRename() {
        let chosen = selectedItems
        if chosen.count == 1 { renamingPath = chosen[0].id } else if chosen.count > 1 { sheet = .batchRename }
    }

    func commitRename(_ path: String, to name: String) {
        renamingPath = nil
        let url = URL(fileURLWithPath: path)
        guard name != url.lastPathComponent.replacingOccurrences(of: ":", with: "/") else { return }
        if let batch = services.performNow({ try services.operations.rename(url, to: name) }), let renamed = batch.resultingURLs.first {
            selection = [renamed.path]
        }
    }

    func trashSelection() {
        if isTrash { services.deletePermanently(selectedURLs) } else { services.trash(selectedURLs) }
    }

    func duplicateSelection() {
        let urls = selectedURLs
        let operations = services.operations
        services.perform({ try operations.duplicate(urls) }) { [weak self] in self?.select($0) }
    }

    func compressSelection() {
        let urls = selectedURLs
        guard let first = urls.first else { return }
        let archive = services.archive
        services.perform({ try archive.compress(urls, in: first.deletingLastPathComponent()) }) { [weak self] in self?.select($0) }
    }

    func expand(_ url: URL) {
        let archive = services.archive
        services.perform({ try archive.expand(url) }) { [weak self] in self?.select($0) }
    }

    func makeLink() {
        guard let url = selectedURLs.first else { return }
        services.performNow { try services.operations.createSymbolicLink(to: url) }
    }

    private func select(_ batch: OperationBatch) { selection = Set(batch.resultingURLs.map(\.path)) }

    func copySelection() {
        let urls = selectedURLs
        guard !urls.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects(urls.map { $0 as NSURL })
    }

    func copyPaths() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(selectedURLs.map(\.path).joined(separator: "\n"), forType: .string)
    }

    var canPaste: Bool { !Self.fileURLs(on: .general).isEmpty }

    func paste(moving: Bool = false) {
        services.transfer(Self.fileURLs(on: .general), to: targetFolder, kind: moving ? .move : .copy) { [weak self] in self?.select($0) }
    }

    static func fileURLs(on pasteboard: NSPasteboard) -> [URL] {
        (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }

    func quickLook() { QuickLook.shared.toggle(selectedURLs) }

    /// Handles a drop from any view. Returns false when the drop makes no sense, so AppKit animates it back.
    func drop(_ urls: [URL], into folder: URL, modifiers: NSEvent.ModifierFlags) -> Bool {
        guard canDrop(urls, into: folder, copying: modifiers.contains(.option)) else { return false }
        if folder.path == services.trashFolder.path {
            services.trash(urls)
        } else {
            services.transfer(urls, to: folder, kind: services.dropKind(for: urls, into: folder, modifiers: modifiers))
        }
        return true
    }

    func canDrop(_ urls: [URL], into folder: URL, copying: Bool = false) -> Bool {
        !urls.isEmpty && urls.allSatisfy { url in
            url.path != folder.path && !folder.path.hasPrefix(url.path + "/")
                && (copying || url.deletingLastPathComponent().path != folder.path)
        }
    }
}

enum BrowserSheet: String, Identifiable {
    case batchRename, goToFolder, connectToServer
    var id: String { rawValue }
}

extension SearchQuery {
    func accepts(_ item: FileItem) -> Bool {
        !hasFilters || accepts(name: item.name, isFolder: item.isBrowsable, size: item.byteSize, modifiedAt: item.modifiedAt)
    }
}

enum Spotlight {
    static func find(_ query: String, in folder: URL?, limit: Int = 300) throws -> [FileItem] {
        let scope = folder.map { ["-onlyin", $0.path] } ?? []
        let output = try SystemTool.run("/usr/bin/mdfind", scope + [query])
        let hiddenLibrary = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library").path + "/"
        let cloud = hiddenLibrary + "Mobile Documents/"
        var found: [FileItem] = []
        for line in String(decoding: output, as: UTF8.self).split(separator: "\n") {
            let path = String(line)
            if path.hasPrefix(hiddenLibrary) && !path.hasPrefix(cloud) { continue }
            if let item = FileItem.load(URL(fileURLWithPath: path)) { found.append(item) }
            if found.count == limit { break }
        }
        return found
    }
}
