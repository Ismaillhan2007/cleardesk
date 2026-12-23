import AppKit
import ClearDeskCore
import Observation

/// A long-running copy or move shown in the progress strip.
struct Transfer: Identifiable {
    let id = UUID()
    let title: String
    var finished = 0
    var total: Int
    let cancel: CancelFlag
}

final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    var isCancelled: Bool { lock.withLock { cancelled } }
    func cancel() { lock.withLock { cancelled = true } }
}

/// State shared by every window: file operations, undo, preferences, search index, and the desk sweeper.
@MainActor
@Observable
final class AppServices {
    static let shared = AppServices()

    @ObservationIgnored let home = FileManager.default.homeDirectoryForCurrentUser
    @ObservationIgnored let mutationGuard = MutationGuard()
    @ObservationIgnored let operations: FileOperations
    @ObservationIgnored let archive: ArchiveService
    @ObservationIgnored let index: FileIndex
    @ObservationIgnored private let history: OperationHistory
    @ObservationIgnored private let store: PreferencesStore?
    @ObservationIgnored private var indexWatcher: FolderWatcher?
    @ObservationIgnored private var saveTask: Task<Void, Never>?

    let desk = DeskCenter()

    var preferences: BrowserPreferences { didSet { scheduleSave() } }
    private(set) var undoTitle: String?
    private(set) var redoTitle: String?
    private(set) var transfers: [Transfer] = []
    private(set) var isIndexing = false
    /// Background work still changing files. Undo waits for it, so the two never move the same items at once.
    @ObservationIgnored private var runningOperations = 0
    /// Bumped after every change on disk that we made, so windows refresh without waiting for FSEvents.
    private(set) var revision = 0
    var toast: String?
    var errorMessage: String?

    // Window plumbing
    @ObservationIgnored var openWindow: ((BrowserLocation) -> Void)?
    @ObservationIgnored var pendingTabHost: NSWindow?
    @ObservationIgnored var launchRequests: [BrowserLocation] = []

    var trashFolder: URL { home.appendingPathComponent(".Trash") }
    var iCloudFolder: URL { home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs") }

    private init() {
        operations = FileOperations(mutationGuard: mutationGuard)
        history = OperationHistory(operations: operations)
        archive = ArchiveService(mutationGuard: mutationGuard)
        index = FileIndex(excluding: [home.appendingPathComponent("Library")])
        store = try? PreferencesStore(stateDirectory: home.appendingPathComponent("Library/Application Support/ClearDesk"))
        preferences = store?.load() ?? BrowserPreferences()
        desk.services = self
        desk.start()
    }

    // MARK: Search index

    func startIndexing() {
        guard indexWatcher == nil else { return }
        let roots = [home, iCloudFolder, URL(fileURLWithPath: "/Applications"), URL(fileURLWithPath: "/System/Applications")]
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        let index = self.index
        indexWatcher = FolderWatcher(roots: roots, latency: 1) { folders in
            for folder in Set(folders) { index.refresh(folder: folder) }
        }
        isIndexing = true
        DispatchQueue.global(qos: .utility).async {
            for root in roots { index.add(root: root, isCancelled: { false }) }
            DispatchQueue.main.async { self.isIndexing = false }
        }
    }

    // MARK: Running operations

    /// Quick work that should finish before the next frame, like creating or renaming one item.
    @discardableResult
    func performNow(_ work: () throws -> OperationBatch) -> OperationBatch? {
        do {
            let batch = try work()
            finish(batch)
            return batch
        } catch {
            fail(error)
            return nil
        }
    }

    /// Work that may take a while. Runs off the main thread; `then` is called with the result.
    func perform(_ work: @escaping () throws -> OperationBatch, then: ((OperationBatch) -> Void)? = nil) {
        runningOperations += 1
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try work() }
            DispatchQueue.main.async {
                self.runningOperations -= 1
                switch result {
                case .success(let batch):
                    self.finish(batch)
                    then?(batch)
                case .failure(let error):
                    self.fail(error)
                }
            }
        }
    }

    func transfer(_ urls: [URL], to folder: URL, kind: TransferKind, then: ((OperationBatch) -> Void)? = nil) {
        guard !urls.isEmpty else { return }
        let flag = CancelFlag()
        let verb = kind == .move ? "Moving" : "Copying"
        let transfer = Transfer(
            title: "\(verb) \(urls.count == 1 ? "“\(urls[0].lastPathComponent)”" : "\(urls.count) items") to “\(BrowserLocation.at(folder).title)”",
            total: urls.count,
            cancel: flag
        )
        transfers.append(transfer)
        runningOperations += 1
        let prompt = ConflictPrompt()
        let operations = self.operations
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result {
                try operations.transfer(
                    urls,
                    to: folder,
                    kind: kind,
                    onConflict: { incoming, existing in prompt.ask(incoming: incoming, existing: existing) },
                    onProgress: { finished, _ in
                        DispatchQueue.main.async {
                            if let at = self.transfers.firstIndex(where: { $0.id == transfer.id }) { self.transfers[at].finished = finished }
                        }
                    },
                    isCancelled: { flag.isCancelled }
                )
            }
            DispatchQueue.main.async {
                self.transfers.removeAll { $0.id == transfer.id }
                self.runningOperations -= 1
                switch result {
                case .success(let batch):
                    self.finish(batch)
                    then?(batch)
                case .failure(let error):
                    self.fail(error)
                }
            }
        }
    }

    /// Finder's rule for drops: move within a volume, copy across volumes, with ⌥ and ⌘ overriding.
    func dropKind(for urls: [URL], into folder: URL, modifiers: NSEvent.ModifierFlags) -> TransferKind {
        let volume = Self.volumeID(folder)
        let same = urls.allSatisfy { Self.volumeID($0.deletingLastPathComponent()) == volume }
        return .forDrag(sameVolume: same, option: modifiers.contains(.option), command: modifiers.contains(.command))
    }

    private static func volumeID(_ url: URL) -> NSNumber? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.systemNumber] as? NSNumber
    }

    func trash(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let operations = self.operations
        perform({ try operations.trash(urls) })
    }

    func undo() { reverse { try history.undo() } }
    func redo() { reverse { try history.redo() } }

    private func reverse(_ step: () throws -> OperationBatch?) {
        guard runningOperations == 0 else {
            showToast("Wait for the current file operation to finish, or stop it, then try again")
            return
        }
        do {
            guard let batch = try step() else { return }
            noteChanges(batch)
            // If this was a sweep, its saved log entry is now out of date.
            let from = batch.changes.compactMap { change -> URL? in
                if case .moved(let from, _) = change { return from }
                return nil
            }
            try desk.engine?.forgetLastSweep(ifMovedTo: from)
            desk.refresh()
        } catch let error as PartialOperationError {
            // The history already kept both halves, so don't record them again.
            noteChanges(error.completed)
            errorMessage = error.localizedDescription
        } catch {
            fail(error)
        }
    }

    func record(_ batch: OperationBatch) { finish(batch) }

    func fileSystemChanged() { revision += 1 }

    private func finish(_ batch: OperationBatch) {
        history.record(batch)
        noteChanges(batch)
    }

    private func fail(_ error: Error) {
        if let partial = error as? PartialOperationError { finish(partial.completed) } else { noteChanges(nil) }
        errorMessage = error.localizedDescription
    }

    private func noteChanges(_ batch: OperationBatch?) {
        for change in batch?.changes ?? [] {
            switch change {
            case .trashed(let original, let inTrash): preferences.rememberTrashed(inTrash, from: original)
            case .moved(let from, _): if preferences.trashOrigins[from.path] != nil { preferences.forgetTrashed(from) }
            case .created: break
            }
        }
        undoTitle = history.undoTitle
        redoTitle = history.redoTitle
        revision += 1
        desk.refresh()
    }

    // MARK: Trash

    func putBack(_ urls: [URL]) {
        let known = urls.compactMap { url in preferences.trashOrigin(of: url).map { (url: url, origin: $0) } }
        guard !known.isEmpty else {
            errorMessage = "ClearDesk can only put back items that it moved to the Trash. Drag this item to the folder you want instead."
            return
        }
        let operations = self.operations
        perform({
            var changes: [FileChange] = []
            for (url, origin) in known {
                do {
                    changes.append(.moved(from: url, to: try operations.putBack(url, at: origin)))
                } catch {
                    throw PartialOperationError(
                        completed: OperationBatch(title: "Put Back", changes: changes),
                        failedItem: url.lastPathComponent,
                        reason: error.localizedDescription
                    )
                }
            }
            return OperationBatch(title: "Put Back", changes: changes)
        })
    }

    func deletePermanently(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = urls.count == 1
            ? "Are you sure you want to permanently delete “\(urls[0].lastPathComponent)”?"
            : "Are you sure you want to permanently delete \(urls.count) items?"
        alert.informativeText = "You can't undo this action."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Delete").hasDestructiveAction = true
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        let operations = self.operations
        let trash = trashFolder
        perform({
            // Also runs if the delete stops part-way: whatever is gone no longer has a place to go back to.
            defer {
                DispatchQueue.main.async {
                    for url in urls where !UniqueName.isTaken(url) { self.preferences.forgetTrashed(url) }
                }
            }
            try operations.deletePermanently(urls, fromTrash: trash)
            return OperationBatch(title: "Delete", changes: [])
        })
    }

    func emptyTrash() {
        do {
            let contents = try FileManager.default.contentsOfDirectory(at: trashFolder, includingPropertiesForKeys: nil, options: [])
            deletePermanently(contents.filter { $0.lastPathComponent != ".DS_Store" })
        } catch {
            errorMessage = "ClearDesk can't read the Trash. Give it Full Disk Access in System Settings → Privacy & Security."
        }
    }

    // MARK: Attributes

    func setTags(_ tags: [String], on urls: [URL]) {
        changeAttributes(of: urls) { try ($0 as NSURL).setResourceValue(tags, forKey: .tagNamesKey) }
    }

    func setLocked(_ locked: Bool, on urls: [URL]) {
        changeAttributes(of: urls) { url in
            var target = url
            var values = URLResourceValues()
            values.isUserImmutable = locked
            try target.setResourceValues(values)
        }
    }

    private func changeAttributes(of urls: [URL], _ change: (URL) throws -> Void) {
        do {
            for url in urls {
                try mutationGuard.validateModifiable(url)
                try change(url)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
        revision += 1
    }

    // MARK: Favorites and preferences

    var favorites: [URL] {
        if let saved = preferences.favorites { return saved.map { URL(fileURLWithPath: $0, isDirectory: true) } }
        return [URL(fileURLWithPath: "/Applications", isDirectory: true)]
            + ["Desktop", "Documents", "Downloads", "Pictures", "Movies", "Music"].map { home.appendingPathComponent($0, isDirectory: true) }
            + [home]
    }

    func addFavorite(_ url: URL) {
        var paths = favorites.map(\.path)
        guard !paths.contains(url.path) else { return }
        paths.append(url.path)
        preferences.favorites = paths
    }

    func removeFavorite(_ url: URL) {
        preferences.favorites = favorites.map(\.path).filter { $0 != url.path }
    }

    func moveFavorites(from offsets: IndexSet, to destination: Int) {
        var paths = favorites.map(\.path)
        let moving = offsets.map { paths[$0] }
        let before = offsets.filter { $0 < destination }.count
        for offset in offsets.sorted(by: >) { paths.remove(at: offset) }
        paths.insert(contentsOf: moving, at: destination - before)
        preferences.favorites = paths
    }

    private func scheduleSave() {
        guard store != nil else { return }
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            self?.savePreferences()
        }
    }

    func savePreferences() {
        do { try store?.save(preferences) } catch { errorMessage = "Couldn't save settings: \(error.localizedDescription)" }
    }

    func showToast(_ message: String) {
        toast = message
        Task {
            try? await Task.sleep(for: .seconds(4))
            if toast == message { toast = nil }
        }
    }
}

/// Asks what to do about a name clash. Called on a background thread, answers from the main one.
final class ConflictPrompt: @unchecked Sendable {
    private var remembered: ConflictChoice?

    func ask(incoming: URL, existing: URL) -> ConflictChoice {
        if let remembered { return remembered }
        return DispatchQueue.main.sync {
            let alert = NSAlert()
            alert.messageText = "An item named “\(existing.lastPathComponent)” already exists here."
            alert.informativeText = "If you replace it, the existing item goes to the Trash."
            alert.addButton(withTitle: "Keep Both")
            alert.addButton(withTitle: "Replace")
            alert.addButton(withTitle: "Skip")
            alert.addButton(withTitle: "Stop")
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = "Apply to All"
            let choice: ConflictChoice
            switch alert.runModal() {
            case .alertFirstButtonReturn: choice = .keepBoth
            case .alertSecondButtonReturn: choice = .replace
            case .alertThirdButtonReturn: choice = .skip
            default: choice = .stop
            }
            if alert.suppressionButton?.state == .on { remembered = choice }
            return choice
        }
    }
}
