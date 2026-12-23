@testable import ClearDeskCore
import Foundation
import Testing

@Suite("Failure recovery")
struct FailureRecoveryTests {
    @Test("A replace that fails part-way puts the original back")
    func failedReplaceRestoresOriginal() throws {
        let box = try Sandbox()
        try box.file("Work/Plan/original.txt", "old")
        try box.file("Plan/a.txt", "new")
        // Unreadable, so copying the folder stops after it has begun.
        let locked = try box.file("Plan/z.txt", "secret")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)

        #expect(throws: PartialOperationError.self) {
            try box.ops.transfer(
                [box.home.appendingPathComponent("Plan")], to: box.home.appendingPathComponent("Work"),
                kind: .copy, onConflict: { _, _ in .replace }
            )
        }
        #expect(box.text("Work/Plan/original.txt") == "old")
        #expect(box.names("Work/Plan") == ["original.txt"])
        #expect(box.names("Work") == ["Plan"])
    }

    @Test("A failed copy doesn't leave an unfinished item behind")
    func failedCopyLeavesNothing() throws {
        let box = try Sandbox()
        let work = try box.folder("Work")
        try box.file("Plan/a.txt")
        let locked = try box.file("Plan/z.txt")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        #expect(throws: PartialOperationError.self) {
            try box.ops.transfer([box.home.appendingPathComponent("Plan")], to: work, kind: .copy)
        }
        #expect(box.names("Work").isEmpty)
        #expect(box.names("Plan") == ["a.txt", "z.txt"])
    }

    @Test("An undo that stops half-way can be finished later, then redone")
    func partialUndoCanResume() throws {
        let box = try Sandbox()
        let work = try box.folder("Work")
        let urls = [try box.file("a.txt", "a"), try box.file("b.txt", "b")]
        box.history.record(try box.ops.transfer(urls, to: work, kind: .move))

        let away = box.home.appendingPathComponent("away")
        try FileManager.default.moveItem(at: work.appendingPathComponent("a.txt"), to: away)
        #expect(throws: PartialOperationError.self) { try box.history.undo() }
        #expect(box.text("b.txt") == "b")

        try FileManager.default.moveItem(at: away, to: work.appendingPathComponent("a.txt"))
        _ = try box.history.undo()
        #expect(box.text("a.txt") == "a")
        #expect(box.text("b.txt") == "b")
        #expect(box.history.undoTitle == nil)

        while box.history.redoTitle != nil { _ = try box.history.redo() }
        #expect(box.names("Work") == ["a.txt", "b.txt"])
    }

    @Test("A step that can never be undone doesn't block older ones")
    func hopelessUndoIsDropped() throws {
        let box = try Sandbox()
        box.history.record(try box.ops.createFile(named: "old.txt", in: box.home))
        box.history.record(try box.ops.createFile(named: "gone.txt", in: box.home))
        try FileManager.default.removeItem(at: box.home.appendingPathComponent("gone.txt"))
        for _ in 0..<2 { #expect(throws: PartialOperationError.self) { try box.history.undo() } }
        _ = try box.history.undo()
        #expect(box.text("old.txt") == nil)
    }

    @Test("Folders with dots in their names keep them when expanding and compressing")
    func dottedFolderNames() throws {
        let box = try Sandbox()
        try box.folder("Release 1.2")
        let zip = try box.file("release.zip")
        let expander = ArchiveService(mutationGuard: MutationGuard(home: box.home)) { _, arguments in
            try FileManager.default.createDirectory(
                atPath: arguments[3] + "/Release 1.2", withIntermediateDirectories: true)
            return Data()
        }
        #expect(try expander.expand(zip).resultingURLs.first?.lastPathComponent == "Release 1.2 (2)")

        try box.folder("Other/Release 1.2")
        let gathered = Gathered()
        let compressor = ArchiveService(mutationGuard: MutationGuard(home: box.home)) { _, arguments in
            gathered.names = try FileManager.default.contentsOfDirectory(atPath: arguments[3]).sorted()
            try Data().write(to: URL(fileURLWithPath: arguments[4]))
            return Data()
        }
        _ = try compressor.compress(
            [box.home.appendingPathComponent("Release 1.2"), box.home.appendingPathComponent("Other/Release 1.2")], in: box.home)
        #expect(gathered.names == ["Release 1.2", "Release 1.2 (2)"])
    }

    @Test("Put Back isn't fooled by a different item with the same name in the Trash")
    func putBackChecksIdentity() throws {
        let box = try Sandbox()
        let original = try box.file("Work/a.txt", "first")
        guard case .trashed(_, let inTrash)? = try box.ops.trash([original]).changes.first else {
            Issue.record("expected a trashed item")
            return
        }
        var saved = BrowserPreferences()
        saved.rememberTrashed(inTrash, from: original)
        let reloaded = try JSONDecoder().decode(BrowserPreferences.self, from: JSONEncoder().encode(saved))
        #expect(reloaded.trashOrigin(of: inTrash)?.path == original.path)

        // Another file takes the same place. The first is kept so its file number can't be reused.
        try FileManager.default.moveItem(at: inTrash, to: box.home.appendingPathComponent("kept"))
        try Data("second".utf8).write(to: inTrash)
        #expect(reloaded.trashOrigin(of: inTrash) == nil)

        saved.forgetTrashed(inTrash)
        #expect(saved.trashOrigins.isEmpty)
    }

    @Test("The Data volume's other spelling of a path is protected too")
    func dataVolumeAlias() {
        let guardian = MutationGuard()
        for path in ["/System/Volumes/Data", "/System/Volumes/Data/Applications", "/System/Volumes/Data/Library",
                     "/System/Volumes/Data/private/etc/hosts"] {
            #expect(!guardian.canModify(URL(fileURLWithPath: path)), "\(path)")
        }
        #expect(guardian.canModify(URL(fileURLWithPath: "/System/Volumes/Data/Applications/Some.app")))
    }
}

private final class Gathered: @unchecked Sendable { var names: [String] = [] }
