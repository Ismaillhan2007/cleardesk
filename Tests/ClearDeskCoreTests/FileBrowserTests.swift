@testable import ClearDeskCore
import Foundation
import Testing

/// Isolated home folder with its own trash. Never touches real user files.
final class Sandbox {
    let root: URL
    let home: URL
    let trash: URL
    let ops: FileOperations
    let history: OperationHistory

    init() throws {
        root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("ClearDeskBrowser-\(UUID().uuidString)")
        home = root.appendingPathComponent("home")
        trash = root.appendingPathComponent("trash")
        try FileManager.default.createDirectory(at: home.appendingPathComponent("Documents"), withIntermediateDirectories: true)
        ops = FileOperations(mutationGuard: MutationGuard(home: home), trash: FolderTrash(folder: trash))
        history = OperationHistory(operations: ops)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    @discardableResult
    func file(_ path: String, _ text: String = "x") throws -> URL {
        let url = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    @discardableResult
    func folder(_ path: String) throws -> URL {
        let url = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func text(_ path: String) -> String? { try? String(contentsOf: home.appendingPathComponent(path), encoding: .utf8) }
    func names(_ path: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: home.appendingPathComponent(path).path)) ?? []).sorted()
    }
}

@Suite("Mutation guard")
struct MutationGuardTests {
    @Test("System locations and home folders can't be modified")
    func protects() throws {
        let box = try Sandbox()
        let guardian = MutationGuard(home: box.home)
        for path in ["/", "/System", "/System/Library/CoreServices/Finder.app", "/usr/bin/ls", "/bin/ls", "/Applications",
                     "/Users", "/Library", "/Volumes/Backup", "/etc/hosts", "/SYSTEM/Library", "/tmp/../usr/bin/ls"] {
            #expect(!guardian.canModify(URL(fileURLWithPath: path)), "\(path)")
        }
        for name in ["", "Desktop", "documents", "Library", "DesktopVault", ".Trash"] {
            #expect(!guardian.canModify(box.home.appendingPathComponent(name)), "\(name)")
        }
        #expect(guardian.canModify(box.home.appendingPathComponent("Documents/a.txt")))
        #expect(guardian.canModify(URL(fileURLWithPath: "/Applications/Some.app")))
        #expect(guardian.canModify(URL(fileURLWithPath: "/usr/local/thing")))
        #expect(guardian.canModify(URL(fileURLWithPath: "/Volumes/Backup/a.txt")))
    }

    @Test("A linked parent can't disguise a protected item")
    func linkedParent() throws {
        let box = try Sandbox()
        let link = box.home.appendingPathComponent("sneaky")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: URL(fileURLWithPath: "/usr"))
        let guardian = MutationGuard(home: box.home)
        #expect(!guardian.canModify(link.appendingPathComponent("bin")))
        #expect(guardian.canModify(link), "the link itself is an ordinary item")
        #expect(throws: FileOperationError.self) { try guardian.validateDestinationFolder(link) }
    }

    @Test("Typed names are validated, and “/” is stored the way Finder stores it")
    func names() throws {
        let guardian = MutationGuard()
        #expect(try guardian.diskName(fromTyped: " 1/2 plan ") == "1:2 plan")
        for bad in ["", "  ", ".", "..", "a:b", "a\nb", "a\0b", String(repeating: "é", count: 200)] {
            #expect(throws: FileOperationError.self) { try guardian.diskName(fromTyped: bad) }
        }
        #expect(throws: Never.self) { try guardian.diskName(fromTyped: "back\\slash") }
    }
}

@Suite("File operations")
struct FileOperationsTests {
    @Test("Create, undo, redo")
    func createUndoRedo() throws {
        let box = try Sandbox()
        let batch = try box.ops.createFile(named: "note.md", contents: Data("hi".utf8), in: box.home)
        box.history.record(batch)
        #expect(box.text("note.md") == "hi")
        _ = try box.history.undo()
        #expect(box.text("note.md") == nil)
        _ = try box.history.redo()
        #expect(box.text("note.md") == "hi")
        _ = try box.history.undo()
        #expect(box.text("note.md") == nil)
        #expect(try box.ops.createFolder(in: box.home).resultingURLs.first?.lastPathComponent == "untitled folder")
        #expect(try box.ops.createFolder(in: box.home).resultingURLs.first?.lastPathComponent == "untitled folder (2)")
    }

    @Test("Move keeps both on a clash and undoes cleanly")
    func moveKeepsBoth() throws {
        let box = try Sandbox()
        let a = try box.file("a.txt", "new")
        try box.file("Work/a.txt", "old")
        let batch = try box.ops.transfer([a], to: box.home.appendingPathComponent("Work"), kind: .move)
        #expect(box.text("Work/a.txt") == "old")
        #expect(box.text("Work/a (2).txt") == "new")
        _ = try box.ops.undo(batch)
        #expect(box.text("a.txt") == "new")
        #expect(box.names("Work") == ["a.txt"])
    }

    @Test("Replace sends the old item to the Trash and undo brings it back")
    func replaceIsRecoverable() throws {
        let box = try Sandbox()
        let a = try box.file("a.txt", "new")
        let work = try box.file("Work/a.txt", "old").deletingLastPathComponent()
        let batch = try box.ops.transfer([a], to: work, kind: .move, onConflict: { _, _ in .replace })
        #expect(box.text("Work/a.txt") == "new")
        #expect(try FileManager.default.contentsOfDirectory(atPath: box.trash.path) == ["a.txt"])
        let redo = try box.ops.undo(batch)
        #expect(box.text("Work/a.txt") == "old")
        #expect(box.text("a.txt") == "new")
        _ = try box.ops.undo(redo)
        #expect(box.text("Work/a.txt") == "new")
    }

    @Test("Replacing a folder with its own child is refused before anything is trashed")
    func replaceParentWithChild() throws {
        let box = try Sandbox()
        try box.file("Outer/Outer/deep.txt", "keep")
        let inner = box.home.appendingPathComponent("Outer/Outer")
        #expect(throws: PartialOperationError.self) {
            try box.ops.transfer([inner], to: box.home, kind: .move, onConflict: { _, _ in .replace })
        }
        #expect(box.text("Outer/Outer/deep.txt") == "keep")
    }

    @Test("A folder can't go inside itself, even through a link")
    func selfContainment() throws {
        let box = try Sandbox()
        let outer = try box.folder("Outer")
        let inner = try box.folder("Outer/Inner")
        let link = box.home.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: inner)
        for target in [outer, inner, link] {
            #expect(throws: PartialOperationError.self) { try box.ops.transfer([outer], to: target, kind: .copy) }
        }
        #expect(box.names("Outer") == ["Inner"])
        // A sibling that merely shares a prefix is fine.
        let sibling = try box.folder("Outer2")
        #expect(throws: Never.self) { try box.ops.transfer([outer], to: sibling, kind: .move) }
    }

    @Test("Moving into the same folder does nothing; copying makes “copy”")
    func sameFolder() throws {
        let box = try Sandbox()
        let a = try box.file("a.txt")
        #expect(try box.ops.transfer([a], to: box.home, kind: .move).changes.isEmpty)
        _ = try box.ops.transfer([a], to: box.home, kind: .copy)
        _ = try box.ops.duplicate([a])
        #expect(box.names("") == ["Documents", "a copy 2.txt", "a copy.txt", "a.txt"])
    }

    @Test("A failure half-way reports what finished, and that part is undoable")
    func partialFailure() throws {
        let box = try Sandbox()
        let a = try box.file("a.txt")
        let work = try box.folder("Work")
        do {
            _ = try box.ops.transfer([a, box.home.appendingPathComponent("ghost.txt")], to: work, kind: .move)
            Issue.record("expected a failure")
        } catch let error as PartialOperationError {
            #expect(error.failedItem == "ghost.txt")
            _ = try box.ops.undo(error.completed)
            #expect(box.text("a.txt") == "x")
        }
    }

    @Test("Rename refuses taken names and supports case-only changes")
    func rename() throws {
        let box = try Sandbox()
        let a = try box.file("a.txt", "a")
        try box.file("b.txt", "b")
        #expect(throws: FileOperationError.nameTaken("b.txt")) { try box.ops.rename(a, to: "b.txt") }
        let batch = try box.ops.rename(a, to: "A.txt")
        #expect(box.names("").contains("A.txt"))
        _ = try box.ops.undo(batch)
        #expect(box.names("").contains("a.txt"))
        #expect(throws: FileOperationError.self) { try box.ops.rename(box.home.appendingPathComponent("Documents"), to: "Docs") }
    }

    @Test("Batch rename can swap names, and rolls back on a clash")
    func batchRename() throws {
        let box = try Sandbox()
        let a = try box.file("a.txt", "a")
        let b = try box.file("b.txt", "b")
        let batch = try box.ops.rename([.init(source: a, newName: "b.txt"), .init(source: b, newName: "a.txt")])
        #expect(box.text("a.txt") == "b")
        #expect(box.text("b.txt") == "a")
        #expect(batch.resultingURLs.map(\.lastPathComponent).sorted() == ["a.txt", "b.txt"])
        _ = try box.ops.undo(batch)
        #expect(box.text("a.txt") == "a")
        try box.file("c.txt", "c")
        #expect(throws: FileOperationError.nameTaken("c.txt")) {
            try box.ops.rename([.init(source: a, newName: "z.txt"), .init(source: b, newName: "c.txt")])
        }
        #expect(throws: FileOperationError.self) {
            try box.ops.rename([.init(source: a, newName: "same.txt"), .init(source: b, newName: "same.txt")])
        }
        #expect(box.names("") == ["Documents", "a.txt", "b.txt", "c.txt"])
    }

    @Test("Batch rename plans")
    func renamePlans() {
        let items = ["IMG_1.jpg", "IMG_2.jpg"].map { FileItem(url: URL(fileURLWithPath: "/x/\($0)"), isDirectory: false) }
        #expect(BatchRenamer.plan(items, mode: .replace(find: "img", with: "Trip")).map(\.newName) == ["Trip_1.jpg", "Trip_2.jpg"])
        #expect(BatchRenamer.plan(items, mode: .add(text: "-old", before: false)).map(\.newName) == ["IMG_1-old.jpg", "IMG_2-old.jpg"])
        #expect(BatchRenamer.plan(items, mode: .format(base: "Photo", startAt: 9)).map(\.newName) == ["Photo 9.jpg", "Photo 10.jpg"])
    }

    @Test("New folder with selection undoes as one step")
    func folderWithSelection() throws {
        let box = try Sandbox()
        let urls = [try box.file("a.txt"), try box.file("b.txt")]
        let batch = try box.ops.createFolder(named: "Group", containing: urls, in: box.home)
        #expect(box.names("Group") == ["a.txt", "b.txt"])
        _ = try box.ops.undo(batch)
        #expect(box.names("") == ["Documents", "a.txt", "b.txt"])
    }

    @Test("Undoing a move recreates a missing folder and never displaces a newer file")
    func undoEdgeCases() throws {
        let box = try Sandbox()
        let a = try box.file("Old/a.txt", "first")
        let work = try box.folder("Work")
        let batch = try box.ops.transfer([a], to: work, kind: .move)
        try FileManager.default.removeItem(at: box.home.appendingPathComponent("Old"))
        try box.file("Old/a.txt", "newer")
        _ = try box.ops.undo(batch)
        #expect(box.text("Old/a.txt") == "newer")
        #expect(box.text("Old/a (2).txt") == "first")
    }

    @Test("Permanent delete only accepts items directly in the Trash")
    func permanentDelete() throws {
        let box = try Sandbox()
        let keep = try box.file("keep.txt")
        let gone = try box.file("gone.txt")
        _ = try box.ops.trash([gone])
        let trashed = box.trash.appendingPathComponent("gone.txt")
        #expect(throws: FileOperationError.self) { try box.ops.deletePermanently([trashed, keep], fromTrash: box.trash) }
        #expect(FileManager.default.fileExists(atPath: trashed.path), "one bad item must stop the whole request")
        #expect(throws: FileOperationError.self) {
            try box.ops.deletePermanently([box.trash.appendingPathComponent("../home/keep.txt")], fromTrash: box.trash)
        }
        try box.ops.deletePermanently([trashed], fromTrash: box.trash)
        #expect(!FileManager.default.fileExists(atPath: trashed.path))
        #expect(box.text("keep.txt") == "x")
    }

    @Test("Drag rule matches Finder")
    func dragRule() {
        #expect(TransferKind.forDrag(sameVolume: true, option: false, command: false) == .move)
        #expect(TransferKind.forDrag(sameVolume: false, option: false, command: false) == .copy)
        #expect(TransferKind.forDrag(sameVolume: true, option: true, command: false) == .copy)
        #expect(TransferKind.forDrag(sameVolume: false, option: false, command: true) == .move)
    }

    @Test("Archive results land under free names and leave no work folder")
    func archive() throws {
        let box = try Sandbox()
        let a = try box.file("a.txt")
        let b = try box.file("b.txt")
        try box.file("Archive.zip", "existing")
        // Stand-in for ditto: records arguments and creates what the real tool would.
        let service = ArchiveService(mutationGuard: MutationGuard(home: box.home)) { tool, arguments in
            #expect(tool == "/usr/bin/ditto")
            let output = URL(fileURLWithPath: arguments[arguments.count - 1])
            if arguments[0] == "-x" {
                try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
                try Data("1".utf8).write(to: output.appendingPathComponent("one.txt"))
                try Data("2".utf8).write(to: output.appendingPathComponent("two.txt"))
            } else {
                try Data("zip".utf8).write(to: output)
            }
            return Data()
        }
        #expect(try service.compress([a, b], in: box.home).resultingURLs.first?.lastPathComponent == "Archive (2).zip")
        #expect(try service.compress([a], in: box.home).resultingURLs.first?.lastPathComponent == "a.txt.zip")
        #expect(try service.expand(box.home.appendingPathComponent("Archive.zip")).resultingURLs.first?.lastPathComponent == "Archive")
        #expect(box.names("Archive") == ["one.txt", "two.txt"])
        #expect(!box.names("").contains { $0.hasPrefix(".cleardesk") })
        #expect(box.text("Archive.zip") == "existing")
    }
}

@Suite("Browsing")
struct BrowsingTests {
    @Test("Listing hides dotfiles unless asked, follows folder links, and reports missing folders")
    func listing() throws {
        let box = try Sandbox()
        try box.file("Dir/.hidden")
        try box.file("Dir/.DS_Store")
        try box.file("Dir/seen.txt")
        let dir = box.home.appendingPathComponent("Dir")
        #expect(try DirectoryLister.list(dir).map(\.name) == ["seen.txt"])
        #expect(try DirectoryLister.list(dir, showHidden: true).map(\.name).sorted() == [".hidden", "seen.txt"])
        let link = box.home.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: dir)
        #expect(FileItem.load(link)?.isBrowsable == true)
        #expect(try DirectoryLister.list(link).count == 1)
        #expect(throws: (any Error).self) { try DirectoryLister.list(box.home.appendingPathComponent("nope")) }
        #expect(DirectoryLister.measure(dir).items == 3)
    }

    @Test("Sorting is numeric-aware, keeps folders first, and breaks ties by name")
    func sorting() {
        func item(_ name: String, folder: Bool = false, size: Int64 = 0) -> FileItem {
            FileItem(url: URL(fileURLWithPath: "/x/\(name)"), isDirectory: folder, byteSize: size)
        }
        let items = [item("file10", size: 5), item("file2", size: 5), item("zoo", folder: true), item("big", size: 9)]
        #expect(FileSortOrder().sorted(items).map(\.name) == ["zoo", "big", "file2", "file10"])
        #expect(FileSortOrder(key: .size, ascending: false).sorted(items).map(\.name) == ["zoo", "big", "file2", "file10"])
        #expect(FileSortOrder(key: .name, ascending: false, foldersFirst: false).sorted(items).map(\.name) == ["zoo", "file10", "file2", "big"])
    }

    @Test("Date groups come out newest first")
    func grouping() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let ages: [(String, Double)] = [("old", 900), ("today", 0), ("week", 5), ("yesterday", 1)]
        let items = ages.map { FileItem(url: URL(fileURLWithPath: "/x/\($0.0)"), isDirectory: false, modifiedAt: now.addingTimeInterval(-86_400 * $0.1)) }
        let titles = FileGrouping.group(items, by: .dateModified, now: now).map(\.title)
        #expect(titles.prefix(3) == ["Today", "Yesterday", "Previous 7 Days"])
        #expect(titles.count == 4)
    }

    @Test("Back and forward behave like Finder")
    func history() {
        let places = ["/a", "/b", "/c"].map { BrowserLocation.at(URL(fileURLWithPath: $0)) }
        var history = NavigationHistory(start: places[0])
        history.visit(places[1])
        history.visit(places[1])
        #expect(history.backStack.count == 1)
        history.goBack()
        #expect(history.current == places[0] && history.canGoForward)
        history.visit(places[2])
        #expect(!history.canGoForward)
    }

    @Test("Path bar and Go to Folder")
    func paths() {
        #expect(PathTrail.components(of: URL(fileURLWithPath: "/a/b")).map(\.path) == ["/", "/a", "/a/b"])
        let home = URL(fileURLWithPath: "/Users/me")
        #expect(PathTrail.resolve("~/Documents", relativeTo: nil, home: home)?.path == "/Users/me/Documents")
        #expect(PathTrail.resolve("../x", relativeTo: URL(fileURLWithPath: "/a/b"), home: home)?.path == "/a/x")
        #expect(PathTrail.resolve(" ", relativeTo: nil, home: home) == nil)
    }

    @Test("Preferences round-trip, are owner-only, and survive a file from another version")
    func preferences() throws {
        let box = try Sandbox()
        let state = box.root.appendingPathComponent("state")
        let store = try PreferencesStore(stateDirectory: state)
        var prefs = BrowserPreferences()
        prefs.iconSize = 96
        prefs.perFolderView["/a"] = FolderViewSettings(mode: .list)
        try store.save(prefs)
        #expect(store.load() == prefs)
        let file = state.appendingPathComponent("browser.json")
        #expect((try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        try Data(#"{"iconSize": 48, "somethingNew": true}"#.utf8).write(to: file)
        #expect(store.load().iconSize == 48)
        #expect(store.load().showPathBar)
    }
}

@Suite("Whole-Mac search")
struct GlobalSearchTests {
    private func names(_ index: FileIndex, _ text: String, in scope: URL? = nil) -> [String] {
        index.search(SearchQuery(text), within: scope).map(\.url.lastPathComponent)
    }

    @Test("Ranks exact, prefix, word, substring, then all-words and folder matches")
    func ranking() throws {
        let box = try Sandbox()
        for path in ["Roadmap.pdf", "Roadmap draft.pdf", "Q4_Roadmap.pdf", "Myroadmap.pdf", "Taxes 2025/W2 form.pdf", "Taxes 2025/other.txt", "Résumé.docx"] {
            try box.file("Documents/" + path)
        }
        let index = FileIndex()
        index.add(root: box.home)
        #expect(names(index, "roadmap") == ["Roadmap.pdf", "Roadmap draft.pdf", "Q4_Roadmap.pdf", "Myroadmap.pdf"])
        #expect(names(index, "roadmap q4") == ["Q4_Roadmap.pdf"])
        #expect(names(index, "taxes w2") == ["W2 form.pdf"])
        #expect(names(index, "resume") == ["Résumé.docx"])
        #expect(names(index, "rdmp").first == "Roadmap.pdf")
        #expect(names(index, "w2", in: box.home.appendingPathComponent("Documents/Taxes 2025")) == ["W2 form.pdf"])
        #expect(names(index, "w2", in: box.home.appendingPathComponent("Documents/Taxes")).isEmpty)
    }

    @Test("Index follows changes and never leaves its roots through links")
    func incremental() throws {
        let box = try Sandbox()
        try box.file("Secret/hidden-plan.txt")
        let root = try box.folder("Root")
        try box.file("Root/Sub/old.txt")
        try box.file("Root/node_modules/dep.js")
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("escape"), withDestinationURL: box.home.appendingPathComponent("Secret"))
        let index = FileIndex()
        index.add(root: root)
        #expect(names(index, "hidden-plan").isEmpty)
        #expect(names(index, "dep.js").isEmpty)
        let before = index.count
        try box.file("Root/New/Deeper/fresh.txt")
        try FileManager.default.removeItem(at: root.appendingPathComponent("Sub"))
        index.refresh(folder: root)
        #expect(names(index, "fresh") == ["fresh.txt"])
        #expect(names(index, "old.txt").isEmpty)
        #expect(index.count == before + 1)
        index.refresh(folder: box.home.appendingPathComponent("Secret"))
        #expect(names(index, "hidden-plan").isEmpty)
    }

    @Test("Filters parse, and near-misses stay plain text")
    func filters() {
        let query = SearchQuery("invoice kind:pdf size:>1.5mb date:week 12:30 kind:banana size:>x")
        #expect(query.text == "invoice 12:30 kind:banana size:>x")
        #expect(query.kind == .pdf)
        #expect(query.minimumSize == 1_500_000)
        #expect(query.modifiedAfter != nil)
        #expect(query.accepts(name: "a.pdf", isFolder: false, size: 2_000_000, modifiedAt: Date()))
        #expect(!query.accepts(name: "a.pdf", isFolder: false, size: 10, modifiedAt: Date()))
        #expect(!SearchQuery("kind:folder").accepts(name: "a.pdf", isFolder: false, size: 0, modifiedAt: Date()))
        #expect(SearchQuery("ext:.PDF").fileExtension == "pdf")
        #expect(SearchQuery("  ").isEmpty)
    }

    @Test("Spotlight text is escaped")
    func escaping() {
        #expect(SpotlightQuery.contents(#"a" || x == "*\"#) == #"kMDItemTextContent == "a\" || x == \"\*\\"cd"#)
    }
}

@Suite("Sweep undo safety")
struct SweepUndoTests {
    @Test("A failed undo keeps the log entry, and a tampered log can't move files outside")
    func undoKeepsLog() throws {
        let box = try Sandbox()
        let desktop = try box.folder("Desktop")
        let state = box.root.appendingPathComponent("state")
        let vault = box.home.appendingPathComponent("DesktopVault")
        let engine = try FileVaultEngine(desktopURL: desktop, vaultURL: vault, stateURL: state, trash: FolderTrash(folder: box.trash))
        try box.file("Desktop/a.txt")
        try engine.sweepDesktop()

        let log = state.appendingPathComponent("transactions.jsonl")
        let original = try String(contentsOf: log, encoding: .utf8)
        let escaped = original.replacingOccurrences(of: "\\/Desktop\\/a.txt", with: "\\/Documents\\/a.txt")
        #expect(escaped != original)
        try escaped.write(to: log, atomically: true, encoding: .utf8)
        #expect(throws: PathGuardError.self) { try engine.undoLastSweep() }
        #expect(box.names("Documents").isEmpty)
        #expect(engine.canUndo)

        try original.write(to: log, atomically: true, encoding: .utf8)
        #expect(try engine.undoLastSweep() == 1)
        #expect(box.text("Desktop/a.txt") == "x")
        #expect(!engine.canUndo)
    }

    @Test("Moves that finished before a failure are still logged")
    func partialVaultMove() throws {
        let box = try Sandbox()
        let desktop = try box.folder("Desktop")
        let engine = try FileVaultEngine(desktopURL: desktop, vaultURL: box.home.appendingPathComponent("DesktopVault"), stateURL: box.root.appendingPathComponent("state"))
        let a = try box.file("Desktop/a.txt")
        #expect(throws: PathGuardError.self) { try engine.moveItemsToVault([a, desktop.appendingPathComponent("ghost.txt")]) }
        #expect(try engine.undoLastSweep() == 1)
        #expect(box.text("Desktop/a.txt") == "x")
    }
}
