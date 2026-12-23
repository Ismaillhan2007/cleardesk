import Foundation

/// Core engine managing Live Mirror (`~/Desktop`) and Vault (`~/DesktopVault`) operations.
public final class FileVaultEngine: @unchecked Sendable {
    public let desktopURL: URL
    public let vaultURL: URL
    public let pathGuard: PathGuard
    private let transactionLog: TransactionLog
    private let fileManager: FileManager
    private let trash: any TrashService

    public init(
        desktopURL: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop"),
        vaultURL: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("DesktopVault"),
        stateURL: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/ClearDesk"),
        fileManager: FileManager = .default,
        trash: any TrashService = DefaultTrash.make()
    ) throws {
        self.trash = trash
        self.desktopURL = desktopURL.standardizedFileURL
        self.vaultURL = vaultURL.standardizedFileURL
        self.fileManager = fileManager
        self.pathGuard = PathGuard(desktopRoot: self.desktopURL, vaultRoot: self.vaultURL)

        try PathGuard.ensureSecureDirectory(self.vaultURL, fileManager: fileManager)
        self.transactionLog = try TransactionLog(stateDirectory: stateURL, fileManager: fileManager)
    }

    public var canUndo: Bool {
        transactionLog.peekLastBatch() != nil
    }

    public var autoSweepEnabled: Bool {
        transactionLog.loadState().autoSweepEnabled
    }

    public func setAutoSweepEnabled(_ enabled: Bool) throws {
        var state = transactionLog.loadState()
        state.autoSweepEnabled = enabled
        try transactionLog.saveState(state)
    }

    @discardableResult
    public func togglePin(fileName: String) throws -> Bool {
        try pathGuard.validateFileName(fileName)
        var state = transactionLog.loadState()
        let nowPinned: Bool
        if state.pinnedFileNames.contains(fileName) {
            state.pinnedFileNames.remove(fileName)
            nowPinned = false
        } else {
            state.pinnedFileNames.insert(fileName)
            nowPinned = true
        }
        try transactionLog.saveState(state)
        return nowPinned
    }

    public func listItems(settlingNames: Set<String> = []) -> [DeskItem] {
        let state = transactionLog.loadState()
        let desktopItems = scanDirectory(
            desktopURL,
            location: .desktop,
            pinnedNames: state.pinnedFileNames,
            settlingNames: settlingNames
        )
        let vaultItems = scanDirectory(
            vaultURL,
            location: .vault,
            pinnedNames: [],
            settlingNames: []
        )
        return (desktopItems + vaultItems).sorted { lhs, rhs in
            if lhs.location != rhs.location {
                return lhs.location == .desktop
            }
            return lhs.modifiedAt > rhs.modifiedAt
        }
    }

    /// Recursively indexes Desktop and Vault (skipping symlinks, packages, and heavy build dirs) for instant search.
    public func listSearchableItems(settlingNames: Set<String> = [], maxDepth: Int = 5) -> [DeskItem] {
        let state = transactionLog.loadState()
        let desktopItems = scanRecursively(
            root: desktopURL,
            current: desktopURL,
            relativeParent: nil,
            depth: 0,
            maxDepth: maxDepth,
            location: .desktop,
            pinnedNames: state.pinnedFileNames,
            settlingNames: settlingNames
        )
        let vaultItems = scanRecursively(
            root: vaultURL,
            current: vaultURL,
            relativeParent: nil,
            depth: 0,
            maxDepth: maxDepth,
            location: .vault,
            pinnedNames: [],
            settlingNames: []
        )
        return desktopItems + vaultItems
    }

    public func search(_ query: String, settlingNames: Set<String> = [], maxDepth: Int = 5) -> [DeskItem] {
        let index = listSearchableItems(settlingNames: settlingNames, maxDepth: maxDepth)
        return SearchEngine.search(query, in: index)
    }

    /// Lists direct contents of an authorized folder inside Desktop or Vault for in-app navigation.
    public func listContents(ofFolder folderURL: URL) throws -> [DeskItem] {
        let standardized = folderURL.standardizedFileURL
        let root = try pathGuard.validateContainedInAuthorizedRoots(standardized, fileManager: fileManager)

        let values = try standardized.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isPackage != true, values.isSymbolicLink != true else {
            throw PathGuardError.invalidDestination("Target is not a browsable folder.")
        }

        let location: DeskLocation = (root.path == desktopURL.path) ? .desktop : .vault
        let rootPath = root.standardizedFileURL.path
        let folderPath = standardized.path
        let rootPrefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        let relativeParent: String? = folderPath.hasPrefix(rootPrefix)
            ? String(folderPath.dropFirst(rootPrefix.count))
            : standardized.lastPathComponent

        let items = scanDirectory(
            standardized,
            location: location,
            pinnedNames: [],
            settlingNames: [],
            relativeParentPath: relativeParent
        )
        return items.sorted { lhs, rhs in
            if (lhs.kind == .folder) != (rhs.kind == .folder) {
                return lhs.kind == .folder
            }
            return lhs.modifiedAt > rhs.modifiedAt
        }
    }

    /// Moves all settled, unpinned, non-transient Desktop items into the Vault atomically.
    @discardableResult
    public func sweepDesktop(settlingNames: Set<String> = []) throws -> SweepBatch {
        let state = transactionLog.loadState()
        let candidates = scanDirectory(
            desktopURL,
            location: .desktop,
            pinnedNames: state.pinnedFileNames,
            settlingNames: settlingNames
        ).filter { !$0.isPinned && !$0.isSettling }

        return try loggingBatch { records in
            for item in candidates {
                do {
                    records.append(try moveFile(item.url, from: desktopURL, to: vaultURL))
                } catch PathGuardError.symlinkEscapeDetected, PathGuardError.ignoredTransientFile {
                    continue
                }
            }
        }
    }

    @discardableResult
    public func moveToVault(itemURL: URL) throws -> MoveRecord {
        let record = try moveFile(itemURL, from: desktopURL, to: vaultURL)
        try transactionLog.appendBatch(SweepBatch(moves: [record]))
        return record
    }

    @discardableResult
    public func restoreToDesktop(itemURL: URL) throws -> MoveRecord {
        return try moveFile(itemURL, from: vaultURL, to: desktopURL)
    }

    /// Moves a file or folder (from Desktop or Vault) into a target folder inside Desktop or Vault.
    @discardableResult
    public func moveItem(_ sourceURL: URL, intoFolder destinationFolderURL: URL) throws -> MoveRecord {
        let standardizedSource = sourceURL.standardizedFileURL
        let standardizedFolder = destinationFolderURL.standardizedFileURL

        guard fileManager.fileExists(atPath: standardizedSource.path) else {
            throw PathGuardError.sourceDoesNotExist(standardizedSource.path)
        }
        if pathGuard.isIgnoredTransientFile(url: standardizedSource) {
            throw PathGuardError.ignoredTransientFile(standardizedSource.lastPathComponent)
        }

        _ = try pathGuard.validateContainedInAuthorizedRoots(standardizedSource, fileManager: fileManager)
        _ = try pathGuard.validateContainedInAuthorizedRoots(standardizedFolder, fileManager: fileManager)

        let folderValues = try standardizedFolder.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey])
        guard folderValues.isDirectory == true, folderValues.isPackage != true, folderValues.isSymbolicLink != true else {
            throw PathGuardError.invalidDestination("Destination is not a standard folder.")
        }

        let resolvedSource = standardizedSource.resolvingSymlinksInPath().path
        let resolvedFolder = standardizedFolder.resolvingSymlinksInPath().path
        let sourcePrefix = resolvedSource.hasSuffix("/") ? resolvedSource : resolvedSource + "/"

        if resolvedFolder == resolvedSource || resolvedFolder.hasPrefix(sourcePrefix) {
            throw PathGuardError.invalidDestination("Cannot move a folder into itself.")
        }
        if standardizedSource.deletingLastPathComponent().standardizedFileURL.path == standardizedFolder.path {
            throw PathGuardError.invalidDestination("Item is already in this folder.")
        }

        let destination = try pathGuard.safeDestinationURL(
            forName: standardizedSource.lastPathComponent,
            in: standardizedFolder,
            fileManager: fileManager
        )

        try fileManager.moveItem(at: standardizedSource, to: destination)
        return MoveRecord(sourcePath: standardizedSource.path, destinationPath: destination.path)
    }

    /// Moves a file or folder inside Desktop or Vault to the native macOS Trash (safe, recoverable).
    public func deleteItem(_ itemURL: URL) throws {
        let standardized = itemURL.standardizedFileURL
        guard fileManager.fileExists(atPath: standardized.path) else {
            throw PathGuardError.sourceDoesNotExist(standardized.path)
        }
        _ = try pathGuard.validateContainedInAuthorizedRoots(standardized, fileManager: fileManager)
        _ = try trash.trash(standardized)
    }

    /// Moves multiple files/folders into a target folder atomically and logs a batch for 1-click Undo.
    @discardableResult
    public func moveItems(_ sourceURLs: [URL], intoFolder destinationFolderURL: URL) throws -> SweepBatch {
        try loggingBatch { records in
            for url in sourceURLs {
                do {
                    records.append(try moveItem(url, intoFolder: destinationFolderURL))
                } catch PathGuardError.invalidDestination, PathGuardError.ignoredTransientFile {
                    continue
                }
            }
        }
    }

    /// Safely moves multiple items inside Desktop or Vault to the native macOS Trash.
    @discardableResult
    public func deleteItems(_ itemURLs: [URL]) throws -> Int {
        var deleted = 0
        for url in itemURLs {
            try deleteItem(url)
            deleted += 1
        }
        return deleted
    }

    /// Moves multiple Desktop items into Vault as a single undoable batch.
    @discardableResult
    public func moveItemsToVault(_ itemURLs: [URL]) throws -> SweepBatch {
        try loggingBatch { records in
            for url in itemURLs {
                records.append(try moveFile(url, from: desktopURL, to: vaultURL))
            }
        }
    }

    /// Restores multiple Vault items back to Desktop.
    @discardableResult
    public func restoreItemsToDesktop(_ itemURLs: [URL]) throws -> Int {
        var restored = 0
        for url in itemURLs {
            _ = try moveFile(url, from: vaultURL, to: desktopURL)
            restored += 1
        }
        return restored
    }

    /// Creates a collision-safe new folder inside Desktop, Vault, or an authorized subfolder.
    @discardableResult
    public func createFolder(named name: String, in parentFolderURL: URL) throws -> URL {
        let standardizedParent = parentFolderURL.standardizedFileURL
        let desktopPath = desktopURL.resolvingSymlinksInPath().path
        let vaultPath = vaultURL.resolvingSymlinksInPath().path
        let resolvedParent = standardizedParent.resolvingSymlinksInPath().path

        if resolvedParent != desktopPath && resolvedParent != vaultPath {
            _ = try pathGuard.validateContainedInAuthorizedRoots(standardizedParent, fileManager: fileManager)
        }

        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        try pathGuard.validateFileName(trimmed)

        let destination = try pathGuard.safeDestinationURL(
            forName: trimmed,
            in: standardizedParent,
            fileManager: fileManager
        )
        try fileManager.createDirectory(at: destination, withIntermediateDirectories: false)
        return destination
    }

    /// Safely renames a file or folder inside Desktop or Vault without overwriting existing items.
    @discardableResult
    public func renameItem(at itemURL: URL, to newName: String) throws -> URL {
        let standardized = itemURL.standardizedFileURL
        guard fileManager.fileExists(atPath: standardized.path) else {
            throw PathGuardError.sourceDoesNotExist(standardized.path)
        }
        _ = try pathGuard.validateContainedInAuthorizedRoots(standardized, fileManager: fileManager)

        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        try pathGuard.validateFileName(trimmed)

        if standardized.lastPathComponent == trimmed {
            return standardized
        }

        let parentDir = standardized.deletingLastPathComponent()
        let destination = try pathGuard.safeDestinationURL(
            forName: trimmed,
            in: parentDir,
            fileManager: fileManager
        )
        try fileManager.moveItem(at: standardized, to: destination)
        return destination
    }

    /// Reverses the most recent sweep or batch move back to its original folder using collision-safe naming.
    ///
    /// The log entry is only dropped once its items are back. If one item fails, it and the rest stay logged for a retry.
    @discardableResult
    public func undoLastSweep() throws -> Int {
        guard let batch = transactionLog.peekLastBatch() else {
            return 0
        }

        var remaining = batch.moves
        var restoredCount = 0
        do {
            while let record = remaining.last {
                if try restore(record) { restoredCount += 1 }
                remaining.removeLast()
            }
        } catch {
            try transactionLog.replaceLastBatch(with: SweepBatch(id: batch.id, timestamp: batch.timestamp, moves: remaining))
            throw error
        }
        _ = try transactionLog.popLastBatch()
        return restoredCount
    }

    /// Drops the newest log entry after the same moves were already undone elsewhere (the browser's ⌘Z).
    public func forgetLastSweep(ifMovedTo destinations: [URL]) throws {
        guard let batch = transactionLog.peekLastBatch(),
              Set(batch.moves.map(\.destinationPath)) == Set(destinations.map(\.path)) else { return }
        _ = try transactionLog.popLastBatch()
    }

    private func restore(_ record: MoveRecord) throws -> Bool {
        let currentURL = URL(fileURLWithPath: record.destinationPath)
        guard fileManager.fileExists(atPath: currentURL.path) else { return false }
        let originalURL = URL(fileURLWithPath: record.sourcePath)
        let originalParent = originalURL.deletingLastPathComponent()

        // The log is a file on disk, so neither end of a record is trusted until it passes PathGuard.
        _ = try pathGuard.validateContainedInAuthorizedRoots(currentURL, fileManager: fileManager)
        _ = try pathGuard.validateContainedInAuthorizedRoots(originalURL, fileManager: fileManager)
        try fileManager.createDirectory(at: originalParent, withIntermediateDirectories: true)
        let safeTarget = try pathGuard.safeDestinationURL(
            forName: originalURL.lastPathComponent,
            in: originalParent,
            fileManager: fileManager
        )
        try fileManager.moveItem(at: currentURL, to: safeTarget)
        return true
    }

    /// Runs a multi-item move and logs whatever succeeded, even if a later item throws.
    private func loggingBatch(_ body: (inout [MoveRecord]) throws -> Void) throws -> SweepBatch {
        var records: [MoveRecord] = []
        do {
            try body(&records)
        } catch {
            try transactionLog.appendBatch(SweepBatch(moves: records))
            throw error
        }
        let batch = SweepBatch(moves: records)
        try transactionLog.appendBatch(batch)
        return batch
    }

    // MARK: - Private

    private func moveFile(_ sourceURL: URL, from sourceRoot: URL, to destinationRoot: URL) throws -> MoveRecord {
        let standardized = sourceURL.standardizedFileURL
        guard fileManager.fileExists(atPath: standardized.path) else {
            throw PathGuardError.sourceDoesNotExist(standardized.path)
        }
        if pathGuard.isIgnoredTransientFile(url: standardized) {
            throw PathGuardError.ignoredTransientFile(standardized.lastPathComponent)
        }

        try pathGuard.validateContained(standardized, within: sourceRoot, fileManager: fileManager)

        let destination = try pathGuard.safeDestinationURL(
            forName: standardized.lastPathComponent,
            in: destinationRoot,
            fileManager: fileManager
        )

        try fileManager.moveItem(at: standardized, to: destination)
        return MoveRecord(sourcePath: standardized.path, destinationPath: destination.path)
    }

    private func scanDirectory(
        _ root: URL,
        location: DeskLocation,
        pinnedNames: Set<String>,
        settlingNames: Set<String>,
        relativeParentPath: String? = nil
    ) -> [DeskItem] {
        let keys: [URLResourceKey] = [
            .isDirectoryKey,
            .isPackageKey,
            .fileSizeKey,
            .contentModificationDateKey,
            .isHiddenKey
        ]

        guard let urls = try? fileManager.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: keys,
            options: [.skipsSubdirectoryDescendants]
        ) else {
            return []
        }

        return urls.compactMap { url -> DeskItem? in
            if pathGuard.isIgnoredTransientFile(url: url) {
                return nil
            }
            let values = try? url.resourceValues(forKeys: Set(keys))
            if values?.isHidden == true {
                return nil
            }

            let isDir = values?.isDirectory ?? false
            let isPkg = values?.isPackage ?? false
            let size = Int64(values?.fileSize ?? 0)
            let modified = values?.contentModificationDate ?? Date()
            let name = url.lastPathComponent
            let kind = DeskItem.classifyKind(url: url, isDirectory: isDir, isPackage: isPkg)

            return DeskItem(
                name: name,
                url: url.standardizedFileURL,
                kind: kind,
                location: location,
                byteSize: size,
                modifiedAt: modified,
                isPinned: location == .desktop && relativeParentPath == nil && pinnedNames.contains(name),
                isSettling: location == .desktop && relativeParentPath == nil && settlingNames.contains(name),
                isPackage: isPkg,
                relativeParentPath: relativeParentPath
            )
        }
    }

    private static let skippedRecursiveDirectories: Set<String> = [
        ".git",
        "node_modules",
        ".build",
        ".swiftpm",
        "DerivedData",
        "__pycache__",
        ".venv",
        "venv"
    ]

    private func scanRecursively(
        root: URL,
        current: URL,
        relativeParent: String?,
        depth: Int,
        maxDepth: Int,
        location: DeskLocation,
        pinnedNames: Set<String>,
        settlingNames: Set<String>
    ) -> [DeskItem] {
        guard depth <= maxDepth else { return [] }

        let keys: [URLResourceKey] = [
            .isDirectoryKey,
            .isPackageKey,
            .isSymbolicLinkKey,
            .fileSizeKey,
            .contentModificationDateKey,
            .isHiddenKey
        ]

        guard let urls = try? fileManager.contentsOfDirectory(
            at: current,
            includingPropertiesForKeys: keys,
            options: [.skipsSubdirectoryDescendants]
        ) else {
            return []
        }

        var results: [DeskItem] = []
        for url in urls {
            if pathGuard.isIgnoredTransientFile(url: url) {
                continue
            }
            let values = try? url.resourceValues(forKeys: Set(keys))
            if values?.isHidden == true {
                continue
            }

            let isDir = values?.isDirectory ?? false
            let isPkg = values?.isPackage ?? false
            let isSymlink = values?.isSymbolicLink ?? false
            let size = Int64(values?.fileSize ?? 0)
            let modified = values?.contentModificationDate ?? Date()
            let name = url.lastPathComponent
            let kind = DeskItem.classifyKind(url: url, isDirectory: isDir, isPackage: isPkg)

            let isTopLevel = (depth == 0)
            let item = DeskItem(
                name: name,
                url: url.standardizedFileURL,
                kind: kind,
                location: location,
                byteSize: size,
                modifiedAt: modified,
                isPinned: isTopLevel && location == .desktop && pinnedNames.contains(name),
                isSettling: isTopLevel && location == .desktop && settlingNames.contains(name),
                isPackage: isPkg,
                relativeParentPath: relativeParent
            )
            results.append(item)

            // Recurse into normal directories (never into symlinks, macOS packages, or heavy dependency dirs)
            if isDir && !isPkg && !isSymlink && !Self.skippedRecursiveDirectories.contains(name) {
                let nextParent = relativeParent.map { "\($0)/\(name)" } ?? name
                results.append(contentsOf: scanRecursively(
                    root: root,
                    current: url,
                    relativeParent: nextParent,
                    depth: depth + 1,
                    maxDepth: maxDepth,
                    location: location,
                    pinnedNames: pinnedNames,
                    settlingNames: settlingNames
                ))
            }
        }
        return results
    }
}
