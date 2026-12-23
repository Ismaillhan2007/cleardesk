import Foundation

/// One thing that happened on disk, recorded so it can be reversed.
public enum FileChange: Hashable, Codable, Sendable {
    case moved(from: URL, to: URL)
    case created(URL)
    case trashed(original: URL, inTrash: URL)
}

public struct OperationBatch: Hashable, Codable, Sendable {
    /// Menu wording, e.g. “Move of 3 Items”.
    public let title: String
    public var changes: [FileChange]

    public init(title: String, changes: [FileChange]) {
        self.title = title
        self.changes = changes
    }

    /// Where the affected items are now, so the UI can select them.
    public var resultingURLs: [URL] {
        var urls: [URL] = []
        for change in changes {
            switch change {
            case .moved(let from, let to):
                urls.removeAll { $0.path == from.path }
                urls.append(to)
            case .created(let url): urls.append(url)
            case .trashed(let original, _): urls.removeAll { $0.path == original.path }
            }
        }
        return urls
    }
}

/// Raised when a multi-item operation fails part-way. `completed` holds what did happen, so it stays undoable.
public struct PartialOperationError: Error, LocalizedError, Sendable {
    public let completed: OperationBatch
    public let failedItem: String
    public let reason: String
    /// Only set by undo: the changes still waiting to be reversed, in their original order.
    public let remaining: [FileChange]

    public init(completed: OperationBatch, failedItem: String, reason: String, remaining: [FileChange] = []) {
        self.completed = completed
        self.failedItem = failedItem
        self.reason = reason
        self.remaining = remaining
    }

    public var errorDescription: String? {
        completed.changes.isEmpty || !remaining.isEmpty ? reason : "\(reason)\n\nItems before “\(failedItem)” were finished and can be undone."
    }
}

public enum ConflictChoice: Sendable {
    case keepBoth
    /// The existing item goes to the Trash; nothing is ever overwritten in place.
    case replace
    case skip
    case stop
}

public enum TransferKind: Sendable {
    case move
    case copy

    /// Finder's drag rule: same volume moves, another volume copies; ⌥ forces copy and ⌘ forces move.
    public static func forDrag(sameVolume: Bool, option: Bool, command: Bool) -> TransferKind {
        if option { return .copy }
        if command { return .move }
        return sameVolume ? .move : .copy
    }
}

/// Every change the browser makes to disk goes through here.
///
/// Invariants: nothing is overwritten, nothing is hard-deleted except from the Trash on explicit request,
/// `MutationGuard` is consulted before any write, and every result can be undone.
public final class FileOperations: Sendable {
    public typealias ConflictHandler = (_ incoming: URL, _ existing: URL) -> ConflictChoice

    public let mutationGuard: MutationGuard
    private let trashService: any TrashService
    private var fileManager: FileManager { .default }

    public init(mutationGuard: MutationGuard = MutationGuard(), trash: any TrashService = DefaultTrash.make()) {
        self.mutationGuard = mutationGuard
        self.trashService = trash
    }

    // MARK: Create

    public func createFolder(named typed: String = "untitled folder", in folder: URL) throws -> OperationBatch {
        let name = try mutationGuard.diskName(fromTyped: typed)
        try mutationGuard.validateDestinationFolder(folder)
        let target = UniqueName.available(for: name, in: folder, isDirectory: true)
        try fileManager.createDirectory(at: target, withIntermediateDirectories: false)
        return OperationBatch(title: "New Folder", changes: [.created(target)])
    }

    public func createFile(named typed: String, contents: Data = Data(), in folder: URL) throws -> OperationBatch {
        let name = try mutationGuard.diskName(fromTyped: typed)
        try mutationGuard.validateDestinationFolder(folder)
        let target = UniqueName.available(for: name, in: folder)
        // `.withoutOverwriting` closes the gap between picking the name and writing it.
        try contents.write(to: target, options: .withoutOverwriting)
        return OperationBatch(title: "New File", changes: [.created(target)])
    }

    /// Finder's “New Folder with Selection”.
    public func createFolder(named typed: String, containing urls: [URL], in folder: URL) throws -> OperationBatch {
        var batch = try createFolder(named: typed, in: folder)
        guard let target = batch.resultingURLs.first else { return batch }
        do {
            batch.changes += try transfer(urls, to: target, kind: .move).changes
        } catch let error as PartialOperationError {
            batch.changes += error.completed.changes
            throw PartialOperationError(completed: batch, failedItem: error.failedItem, reason: error.reason)
        }
        return OperationBatch(title: "New Folder with Selection", changes: batch.changes)
    }

    public func createSymbolicLink(to url: URL) throws -> OperationBatch {
        let folder = url.deletingLastPathComponent()
        try mutationGuard.validateDestinationFolder(folder)
        let target = UniqueName.available(for: url.lastPathComponent + " link", in: folder, isDirectory: true)
        try fileManager.createSymbolicLink(at: target, withDestinationURL: url)
        return OperationBatch(title: "Make Link", changes: [.created(target)])
    }

    // MARK: Rename

    public func rename(_ url: URL, to typed: String) throws -> OperationBatch {
        let name = try mutationGuard.diskName(fromTyped: typed)
        try requireExists(url)
        try mutationGuard.validateModifiable(url)
        guard name != url.lastPathComponent else { return OperationBatch(title: "Rename", changes: []) }
        let target = url.deletingLastPathComponent().appendingPathComponent(name)
        try renameOnDisk(url, to: target)
        return OperationBatch(title: "Rename", changes: [.moved(from: url, to: target)])
    }

    /// Applies a batch-rename plan. Goes through temporary names so swaps like A→B, B→A work.
    public func rename(_ plan: [BatchRenamer.Step]) throws -> OperationBatch {
        let steps = plan.filter { $0.source.lastPathComponent != $0.newName }
        let targets = try steps.map { step -> URL in
            let name = try mutationGuard.diskName(fromTyped: step.newName)
            try requireExists(step.source)
            try mutationGuard.validateModifiable(step.source)
            return step.source.deletingLastPathComponent().appendingPathComponent(name)
        }
        let sources = Set(steps.map { $0.source.path.lowercased() })
        var seen: Set<String> = []
        for target in targets {
            let key = target.path.lowercased()
            guard seen.insert(key).inserted, sources.contains(key) || !UniqueName.isTaken(target) else {
                throw FileOperationError.nameTaken(target.lastPathComponent)
            }
        }

        var parked: [(source: URL, temporary: URL, target: URL)] = []
        var finished = 0
        do {
            for (step, target) in zip(steps, targets) {
                let temporary = step.source.deletingLastPathComponent().appendingPathComponent(".cleardesk-\(UUID().uuidString)")
                try fileManager.moveItem(at: step.source, to: temporary)
                parked.append((step.source, temporary, target))
            }
            for entry in parked {
                try fileManager.moveItem(at: entry.temporary, to: entry.target)
                finished += 1
            }
        } catch {
            // All or nothing: put every name back, via the parked name so swaps can't collide.
            for entry in parked.prefix(finished) { try? fileManager.moveItem(at: entry.target, to: entry.temporary) }
            for entry in parked { try? fileManager.moveItem(at: entry.temporary, to: entry.source) }
            throw error
        }
        return OperationBatch(
            title: "Rename of \(Self.count(parked.count))",
            changes: parked.flatMap { [.moved(from: $0.source, to: $0.temporary)] }
                + parked.map { .moved(from: $0.temporary, to: $0.target) }
        )
    }

    // MARK: Move, copy, duplicate

    /// Moves or copies items into `folder`. `onConflict` decides each name clash (default: keep both).
    public func transfer(
        _ urls: [URL],
        to folder: URL,
        kind: TransferKind,
        onConflict: ConflictHandler = { _, _ in .keepBoth },
        onProgress: (_ finished: Int, _ total: Int) -> Void = { _, _ in },
        isCancelled: () -> Bool = { false }
    ) throws -> OperationBatch {
        try mutationGuard.validateDestinationFolder(folder)
        let destination = folder.standardizedFileURL
        let title = (kind == .move ? "Move of " : "Copy of ") + Self.count(urls.count)
        var changes: [FileChange] = []

        for (index, url) in urls.enumerated() {
            if isCancelled() { break }
            do {
                let source = url.standardizedFileURL
                try requireExists(source)
                if kind == .move { try mutationGuard.validateModifiable(source) }
                try requireNotInside(source, destination)

                let inSameFolder = MutationGuard.canonicalPath(source)
                    == MutationGuard.canonicalPath(destination.appendingPathComponent(source.lastPathComponent))
                if inSameFolder && kind == .move {
                    onProgress(index + 1, urls.count)
                    continue
                }

                let isFolder = isRealDirectory(source)
                var target = destination.appendingPathComponent(source.lastPathComponent)
                var displaced: FileChange?
                if inSameFolder {
                    target = UniqueName.duplicate(of: source.lastPathComponent, in: destination, isDirectory: isFolder)
                } else if UniqueName.isTaken(target) {
                    switch onConflict(source, target) {
                    case .keepBoth:
                        target = UniqueName.available(for: source.lastPathComponent, in: destination, isDirectory: isFolder)
                    case .replace:
                        // Replacing a folder with something that lives inside it would trash the source.
                        try requireNotInside(target, source)
                        try mutationGuard.validateModifiable(target)
                        displaced = .trashed(original: target, inTrash: try trashService.trash(target))
                    case .skip:
                        onProgress(index + 1, urls.count)
                        continue
                    case .stop:
                        return OperationBatch(title: title, changes: changes)
                    }
                }

                do {
                    if kind == .move {
                        try fileManager.moveItem(at: source, to: target)
                    } else {
                        try fileManager.copyItem(at: source, to: target)
                    }
                } catch {
                    changes += recover(from: error, kind: kind, target: target, displaced: displaced)
                    throw error
                }
                if let displaced { changes.append(displaced) }
                changes.append(kind == .move ? .moved(from: source, to: target) : .created(target))
                onProgress(index + 1, urls.count)
            } catch {
                throw partial(title, changes, url, error)
            }
        }
        return OperationBatch(title: title, changes: changes)
    }

    public func duplicate(_ urls: [URL]) throws -> OperationBatch {
        try each(urls, title: "Duplicate of \(Self.count(urls.count))") { url in
            let folder = url.deletingLastPathComponent()
            try mutationGuard.validateDestinationFolder(folder)
            let target = UniqueName.duplicate(of: url.lastPathComponent, in: folder, isDirectory: isRealDirectory(url))
            try fileManager.copyItem(at: url, to: target)
            return .created(target)
        }
    }

    // MARK: Trash

    public func trash(_ urls: [URL]) throws -> OperationBatch {
        try each(urls, title: "Move of \(Self.count(urls.count)) to Trash") { url in
            try mutationGuard.validateModifiable(url)
            return .trashed(original: url, inTrash: try trashService.trash(url))
        }
    }

    /// The only permanent delete in ClearDesk. Accepts nothing but direct children of the Trash folder.
    public func deletePermanently(_ urls: [URL], fromTrash trashFolder: URL) throws {
        let trashPath = trashFolder.standardizedFileURL.resolvingSymlinksInPath().path
        for url in urls {
            let parent = url.standardizedFileURL.deletingLastPathComponent().resolvingSymlinksInPath().path
            guard parent == trashPath, trashPath != "/" else {
                throw FileOperationError.notInTrash(url.lastPathComponent)
            }
        }
        for url in urls { try fileManager.removeItem(at: url) }
    }

    // MARK: Undo

    /// Reverses a batch, newest change first. The returned batch reverses *that*, which is what redo uses.
    public func undo(_ batch: OperationBatch) throws -> OperationBatch {
        var inverse: [FileChange] = []
        for (index, change) in batch.changes.enumerated().reversed() {
            do {
                switch change {
                case .moved(let from, let to):
                    inverse.append(.moved(from: to, to: try putBack(to, at: from)))
                case .trashed(let original, let inTrash):
                    inverse.append(.moved(from: inTrash, to: try putBack(inTrash, at: original)))
                case .created(let url):
                    try requireExists(url)
                    try mutationGuard.validateModifiable(url)
                    inverse.append(.trashed(original: url, inTrash: try trashService.trash(url)))
                }
            } catch {
                let item: URL
                switch change {
                case .moved(_, let to): item = to
                case .created(let url): item = url
                case .trashed(let original, _): item = original
                }
                throw PartialOperationError(
                    completed: OperationBatch(title: batch.title, changes: inverse),
                    failedItem: item.lastPathComponent,
                    reason: error.localizedDescription,
                    remaining: Array(batch.changes[...index])
                )
            }
        }
        return OperationBatch(title: batch.title, changes: inverse)
    }

    /// Returns an item to a former path, recreating its folder if needed and never displacing a newer item.
    public func putBack(_ url: URL, at original: URL) throws -> URL {
        try requireExists(url)
        try mutationGuard.validateModifiable(original)
        let folder = original.deletingLastPathComponent()
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        try mutationGuard.validateDestinationFolder(folder)
        if isSameItem(url, original) {
            try renameOnDisk(url, to: original)
            return original
        }
        let target = UniqueName.available(for: original.lastPathComponent, in: folder, isDirectory: isRealDirectory(url))
        try fileManager.moveItem(at: url, to: target)
        return target
    }

    // MARK: Helpers

    private static func count(_ n: Int) -> String { n == 1 ? "1 Item" : "\(n) Items" }

    private func each(_ urls: [URL], title: String, _ body: (URL) throws -> FileChange) throws -> OperationBatch {
        var changes: [FileChange] = []
        for url in urls {
            do {
                try requireExists(url)
                changes.append(try body(url))
            } catch {
                throw partial(title, changes, url, error)
            }
        }
        return OperationBatch(title: title, changes: changes)
    }

    /// Cleans up after a move or copy that failed part-way. Returns whatever couldn't be put right, so it stays undoable.
    private func recover(from error: any Error, kind: TransferKind, target: URL, displaced: FileChange?) -> [FileChange] {
        // The name was free a moment ago, so what's there is our unfinished item, unless someone else just took the name.
        let isOurs = (error as? CocoaError)?.code != .fileWriteFileExists
        // After a failed move between volumes the target may hold the only full copy, so that one is left in place.
        if kind == .copy, isOurs, UniqueName.isTaken(target) { _ = try? trashService.trash(target) }

        let leftover: [FileChange] = isOurs && UniqueName.isTaken(target) ? [.created(target)] : []
        guard let displaced, case .trashed(let original, let inTrash) = displaced else { return leftover }
        if !UniqueName.isTaken(original), (try? fileManager.moveItem(at: inTrash, to: original)) != nil { return [] }
        return [displaced] + leftover
    }

    private func partial(_ title: String, _ changes: [FileChange], _ url: URL, _ error: any Error) -> PartialOperationError {
        PartialOperationError(
            completed: OperationBatch(title: title, changes: changes),
            failedItem: url.lastPathComponent,
            reason: error.localizedDescription
        )
    }

    private func requireExists(_ url: URL) throws {
        guard UniqueName.isTaken(url) else { throw FileOperationError.sourceMissing(url.lastPathComponent) }
    }

    /// Rejects placing `source` into itself or one of its own subfolders.
    private func requireNotInside(_ source: URL, _ destination: URL) throws {
        guard isRealDirectory(source) else { return }
        let sourcePath = MutationGuard.canonicalPath(source)
        let destinationPath = MutationGuard.comparable(destination.resolvingSymlinksInPath().path)
        if destinationPath == sourcePath || destinationPath.hasPrefix(sourcePath + "/") {
            throw FileOperationError.intoItself(source.lastPathComponent)
        }
    }

    private func isRealDirectory(_ url: URL) -> Bool { UniqueName.isRealDirectory(url) }

    private func isSameItem(_ a: URL, _ b: URL) -> Bool {
        guard let left = try? fileManager.attributesOfItem(atPath: a.path),
              let right = try? fileManager.attributesOfItem(atPath: b.path),
              let leftID = left[.systemFileNumber] as? NSNumber, let rightID = right[.systemFileNumber] as? NSNumber,
              let leftVolume = left[.systemNumber] as? NSNumber, let rightVolume = right[.systemNumber] as? NSNumber else {
            return false
        }
        return leftID == rightID && leftVolume == rightVolume
    }

    /// Case-only renames (“notes” → “Notes”) hit the same item on macOS volumes, so go through a temporary name.
    private func renameOnDisk(_ url: URL, to target: URL) throws {
        let caseOnly = url.path != target.path && url.path.lowercased() == target.path.lowercased() && isSameItem(url, target)
        if UniqueName.isTaken(target) {
            guard caseOnly else { throw FileOperationError.nameTaken(target.lastPathComponent) }
            let temporary = url.deletingLastPathComponent().appendingPathComponent(".cleardesk-\(UUID().uuidString)")
            try fileManager.moveItem(at: url, to: temporary)
            do {
                try fileManager.moveItem(at: temporary, to: target)
            } catch {
                try fileManager.moveItem(at: temporary, to: url)
                throw error
            }
        } else {
            try fileManager.moveItem(at: url, to: target)
        }
    }
}
