import AppKit
import ClearDeskCore
import Foundation
import Observation

public enum SidebarSection: String, CaseIterable, Identifiable, Hashable {
    case all = "All Files"
    case desktop = "On Desktop"
    case vault = "Vault"
    case folders = "Folders"
    case documents = "Documents"
    case images = "Images"

    public var id: String { rawValue }

    public var symbolName: String {
        switch self {
        case .all: return "macwindow"
        case .desktop: return "menubar.dock.rectangle"
        case .vault: return "archivebox"
        case .folders: return "folder.fill"
        case .documents: return "doc.text"
        case .images: return "photo"
        }
    }
}

@MainActor
@Observable
final class ClearDeskViewModel {
    private let engine: FileVaultEngine
    private var watcher: DesktopWatcher?
    private var settlingNames: Set<String> = []
    private var autoSweepTask: Task<Void, Never>?

    var items: [DeskItem] = []
    var searchableItems: [DeskItem] = []
    var folderStack: [URL] = []
    var currentFolderItems: [DeskItem] = []
    var selectedSection: SidebarSection = .all
    var selectedItemIDs: Set<DeskItem.ID> = []
    var lastSelectedID: DeskItem.ID?
    var searchText: String = ""
    var autoSweepEnabled: Bool = false
    var hudMessage: String?
    var canUndo: Bool = false
    var errorMessage: String?

    // Rename & New Folder sheet state
    var itemBeingRenamed: DeskItem?
    var renameDraft: String = ""
    var isCreatingFolder: Bool = false
    var newFolderDraft: String = "Untitled Folder"

    init() {
        do {
            self.engine = try FileVaultEngine()
            self.autoSweepEnabled = engine.autoSweepEnabled
            self.canUndo = engine.canUndo
            refresh()
            startWatching()
        } catch {
            fatalError("Failed to initialize ClearDesk engine: \(error.localizedDescription)")
        }
    }

    var desktopCount: Int {
        items.filter { $0.location == .desktop }.count
    }

    var sweepableDesktopCount: Int {
        items.filter { $0.location == .desktop && !$0.isPinned && !$0.isSettling }.count
    }

    var currentFolderURL: URL? {
        folderStack.last
    }

    var isInsideFolder: Bool {
        !folderStack.isEmpty
    }

    var navigationTitleText: String {
        if let folder = currentFolderURL, !isSearching {
            return folder.lastPathComponent
        }
        return selectedSection.rawValue
    }

    var visibleItems: [DeskItem] {
        if isInsideFolder && !isSearching {
            return currentFolderItems
        }
        return filteredItems
    }

    var selectedItems: [DeskItem] {
        visibleItems.filter { selectedItemIDs.contains($0.id) }
    }

    var primarySelectedItem: DeskItem? {
        if let lastSelectedID, selectedItemIDs.contains(lastSelectedID) {
            return visibleItems.first { $0.id == lastSelectedID }
        }
        return selectedItems.first
    }

    func handleItemClick(_ item: DeskItem, modifiers: NSEvent.ModifierFlags) {
        let ordered = visibleItems
        if modifiers.contains(.shift),
           let anchorID = lastSelectedID,
           let anchorIdx = ordered.firstIndex(where: { $0.id == anchorID }),
           let targetIdx = ordered.firstIndex(where: { $0.id == item.id }) {
            let range = min(anchorIdx, targetIdx)...max(anchorIdx, targetIdx)
            selectedItemIDs = Set(ordered[range].map(\.id))
        } else if modifiers.contains(.command) {
            if selectedItemIDs.contains(item.id) {
                selectedItemIDs.remove(item.id)
            } else {
                selectedItemIDs.insert(item.id)
                lastSelectedID = item.id
            }
        } else {
            selectedItemIDs = [item.id]
            lastSelectedID = item.id
        }
    }

    func selectAllVisible() {
        selectedItemIDs = Set(visibleItems.map(\.id))
        lastSelectedID = visibleItems.last?.id
    }

    func clearSelection() {
        selectedItemIDs.removeAll()
        lastSelectedID = nil
    }

    func itemsForAction(clickedItem: DeskItem) -> [DeskItem] {
        if selectedItemIDs.contains(clickedItem.id) && selectedItems.count > 1 {
            return selectedItems
        }
        return [clickedItem]
    }

    func dragPayload(for item: DeskItem) -> String {
        let batch = itemsForAction(clickedItem: item)
        return batch.map(\.url.path).joined(separator: "\n")
    }

    func dragCount(for item: DeskItem) -> Int {
        itemsForAction(clickedItem: item).count
    }

    var isSearching: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func count(for section: SidebarSection) -> Int {
        switch section {
        case .all: return items.count
        case .desktop: return items.filter { $0.location == .desktop }.count
        case .vault: return items.filter { $0.location == .vault }.count
        case .folders: return items.filter { $0.kind == .folder }.count
        case .documents: return items.filter { $0.kind == .document }.count
        case .images: return items.filter { $0.kind == .image }.count
        }
    }

    var filteredItems: [DeskItem] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let pool: [DeskItem]
        if query.isEmpty {
            pool = items
        } else {
            let source = searchableItems.isEmpty ? items : searchableItems
            pool = SearchEngine.search(query, in: source)
        }

        return pool.filter { item in
            switch selectedSection {
            case .all: return true
            case .desktop: return item.location == .desktop
            case .vault: return item.location == .vault
            case .folders: return item.kind == .folder
            case .documents: return item.kind == .document
            case .images: return item.kind == .image
            }
        }
    }

    func refresh() {
        let currentSettling = settlingNames
        items = engine.listItems(settlingNames: currentSettling)
        canUndo = engine.canUndo

        // Refresh currently opened folder contents (or step back if folder was moved/deleted)
        while let activeFolder = folderStack.last {
            if let contents = try? engine.listContents(ofFolder: activeFolder) {
                currentFolderItems = contents
                break
            } else {
                folderStack.removeLast()
                currentFolderItems = []
            }
        }
        if folderStack.isEmpty {
            currentFolderItems = []
        }

        let validIDs = Set(items.map(\.id))
            .union(currentFolderItems.map(\.id))
            .union(searchableItems.map(\.id))
        selectedItemIDs = selectedItemIDs.intersection(validIDs)
        if let lastSelectedID, !selectedItemIDs.contains(lastSelectedID) {
            self.lastSelectedID = selectedItemIDs.first
        }

        // Refresh recursive search index off the main thread so UI stays instant.
        let engineRef = engine
        Task.detached(priority: .utility) {
            let indexed = engineRef.listSearchableItems(settlingNames: currentSettling)
            await MainActor.run { [weak self] in
                self?.searchableItems = indexed
            }
        }
    }

    func sweepDesktop() {
        do {
            let batch = try engine.sweepDesktop(settlingNames: settlingNames)
            refresh()
            if !batch.moves.isEmpty {
                let count = batch.moves.count
                showHUD("Swept \(count) item\(count == 1 ? "" : "s") into Vault")
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func moveItemsToVault(_ targetItems: [DeskItem]) {
        let desktopOnly = targetItems.filter { $0.location == .desktop && !$0.isSettling }
        guard !desktopOnly.isEmpty else { return }
        do {
            let batch = try engine.moveItemsToVault(desktopOnly.map(\.url))
            clearSelection()
            refresh()
            if !batch.moves.isEmpty {
                let n = batch.moves.count
                showHUD(n == 1 ? "Moved “\(desktopOnly[0].name)” to Vault" : "Moved \(n) items to Vault")
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func restoreItemsToDesktop(_ targetItems: [DeskItem]) {
        let vaultOnly = targetItems.filter { $0.location == .vault }
        guard !vaultOnly.isEmpty else { return }
        do {
            let count = try engine.restoreItemsToDesktop(vaultOnly.map(\.url))
            clearSelection()
            refresh()
            if count > 0 {
                showHUD(count == 1 ? "Restored “\(vaultOnly[0].name)” to Desktop" : "Restored \(count) items to Desktop")
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func availableTargetFolders(for targetItems: [DeskItem]) -> [DeskItem] {
        let excludedIDs = Set(targetItems.map(\.id))
        let commonParent: String? = {
            let parents = Set(targetItems.map { $0.url.deletingLastPathComponent().standardizedFileURL.path })
            return parents.count == 1 ? parents.first : nil
        }()

        var combined: [DeskItem] = []
        var seen: Set<String> = []
        for candidate in (currentFolderItems + items) {
            guard candidate.kind == .folder,
                  !candidate.isPackage,
                  !excludedIDs.contains(candidate.id),
                  candidate.url.standardizedFileURL.path != commonParent,
                  !seen.contains(candidate.id) else {
                continue
            }
            seen.insert(candidate.id)
            combined.append(candidate)
        }
        return combined
    }

    func moveItems(_ targetItems: [DeskItem], into folder: DeskItem) {
        moveItemsByPaths(targetItems.map(\.url.path), intoFolderURL: folder.url, folderDisplayName: folder.name)
    }

    @discardableResult
    func moveItemsByPayload(_ payload: String, intoFolderURL folderURL: URL, folderDisplayName: String) -> Bool {
        let paths = payload
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map(String.init)
        return moveItemsByPaths(paths, intoFolderURL: folderURL, folderDisplayName: folderDisplayName)
    }

    @discardableResult
    func moveItemsByPaths(_ sourcePaths: [String], intoFolderURL folderURL: URL, folderDisplayName: String) -> Bool {
        let targetPath = folderURL.standardizedFileURL.path
        let urls = sourcePaths
            .map { URL(fileURLWithPath: $0).standardizedFileURL }
            .filter { $0.path != targetPath }
        guard !urls.isEmpty else { return false }

        do {
            let batch = try engine.moveItems(urls, intoFolder: folderURL)
            clearSelection()
            refresh()
            let count = batch.moves.count
            if count > 0 {
                showHUD(
                    count == 1
                        ? "Moved “\(urls[0].lastPathComponent)” into “\(folderDisplayName)”"
                        : "Moved \(count) items into “\(folderDisplayName)”"
                )
                return true
            }
            return false
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func deleteItems(_ targetItems: [DeskItem]) {
        guard !targetItems.isEmpty else { return }
        do {
            let count = try engine.deleteItems(targetItems.map(\.url))
            clearSelection()
            refresh()
            if count > 0 {
                showHUD(count == 1 ? "Moved “\(targetItems[0].name)” to Trash" : "Moved \(count) items to Trash")
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func beginNewFolder() {
        newFolderDraft = "Untitled Folder"
        isCreatingFolder = true
    }

    func commitNewFolder() {
        let parentURL: URL
        if let currentFolderURL {
            parentURL = currentFolderURL
        } else if selectedSection == .desktop {
            parentURL = engine.desktopURL
        } else {
            parentURL = engine.vaultURL
        }
        do {
            let created = try engine.createFolder(named: newFolderDraft, in: parentURL)
            isCreatingFolder = false
            refresh()
            showHUD("Created “\(created.lastPathComponent)”")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func beginRename(_ item: DeskItem) {
        itemBeingRenamed = item
        renameDraft = item.name
    }

    func commitRename() {
        guard let item = itemBeingRenamed else { return }
        do {
            let renamed = try engine.renameItem(at: item.url, to: renameDraft)
            itemBeingRenamed = nil
            clearSelection()
            refresh()
            showHUD("Renamed to “\(renamed.lastPathComponent)”")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func revealVaultInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([engine.vaultURL])
    }

    func undoLastSweep() {
        do {
            let restored = try engine.undoLastSweep()
            refresh()
            if restored > 0 {
                showHUD("Restored \(restored) item\(restored == 1 ? "" : "s") to Desktop")
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func togglePin(_ item: DeskItem) {
        do {
            let pinned = try engine.togglePin(fileName: item.name)
            refresh()
            showHUD(pinned ? "Pinned “\(item.name)” to Desktop" : "Unpinned “\(item.name)”")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func setAutoSweep(_ enabled: Bool) {
        do {
            try engine.setAutoSweepEnabled(enabled)
            autoSweepEnabled = enabled
            if enabled {
                scheduleAutoSweepIfNeeded()
            } else {
                autoSweepTask?.cancel()
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func openItems(_ targetItems: [DeskItem]) {
        if targetItems.count == 1, let single = targetItems.first {
            openItem(single)
            return
        }
        for item in targetItems where item.kind != .folder || item.isPackage {
            NSWorkspace.shared.open(item.url)
        }
    }

    func openItem(_ item: DeskItem) {
        if item.kind == .folder && !item.isPackage {
            enterFolder(item.url)
        } else {
            NSWorkspace.shared.open(item.url)
        }
    }

    func enterFolder(_ folderURL: URL) {
        let standardized = folderURL.standardizedFileURL
        do {
            let contents = try engine.listContents(ofFolder: standardized)
            searchText = ""
            clearSelection()
            folderStack = buildBreadcrumbStack(for: standardized)
            currentFolderItems = contents
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func navigateBack() {
        guard !folderStack.isEmpty else { return }
        folderStack.removeLast()
        clearSelection()
        if let parent = folderStack.last {
            currentFolderItems = (try? engine.listContents(ofFolder: parent)) ?? []
        } else {
            currentFolderItems = []
        }
    }

    func navigateToBreadcrumb(index: Int) {
        if index < 0 {
            exitFolderNavigation()
            return
        }
        guard index < folderStack.count else { return }
        folderStack = Array(folderStack.prefix(index + 1))
        clearSelection()
        if let target = folderStack.last {
            currentFolderItems = (try? engine.listContents(ofFolder: target)) ?? []
        }
    }

    func exitFolderNavigation() {
        folderStack.removeAll()
        currentFolderItems = []
        clearSelection()
    }

    private func buildBreadcrumbStack(for folderURL: URL) -> [URL] {
        let targetPath = folderURL.standardizedFileURL.path
        let desktopPath = engine.desktopURL.standardizedFileURL.path
        let vaultPath = engine.vaultURL.standardizedFileURL.path

        let baseRoot: URL
        if targetPath.hasPrefix(desktopPath + "/") {
            baseRoot = engine.desktopURL
        } else if targetPath.hasPrefix(vaultPath + "/") {
            baseRoot = engine.vaultURL
        } else {
            return [folderURL]
        }

        let relPath = String(targetPath.dropFirst(baseRoot.path.count + 1))
        let components = relPath.split(separator: "/").map(String.init)
        var stack: [URL] = []
        var cursor = baseRoot
        for comp in components {
            cursor = cursor.appendingPathComponent(comp)
            stack.append(cursor.standardizedFileURL)
        }
        return stack
    }

    func revealInFinder(_ item: DeskItem) {
        NSWorkspace.shared.activateFileViewerSelecting([item.url])
    }

    func quickLook(_ item: DeskItem) {
        QuickLookCoordinator.shared.preview(url: item.url)
    }

    // MARK: - Private

    private func startWatching() {
        let watcher = DesktopWatcher(desktopURL: engine.desktopURL, debounceInterval: 2.0) { [weak self] settling in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.settlingNames = settling
                self.refresh()
                if self.autoSweepEnabled && settling.isEmpty && self.sweepableDesktopCount > 0 {
                    self.scheduleAutoSweepIfNeeded()
                }
            }
        }
        watcher.start()
        self.watcher = watcher
    }

    private func scheduleAutoSweepIfNeeded() {
        autoSweepTask?.cancel()
        guard autoSweepEnabled else { return }
        autoSweepTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, let self, self.autoSweepEnabled else { return }
            if self.sweepableDesktopCount > 0 {
                self.sweepDesktop()
            }
        }
    }

    private func showHUD(_ message: String) {
        hudMessage = message
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            if self?.hudMessage == message {
                self?.hudMessage = nil
            }
        }
    }
}
