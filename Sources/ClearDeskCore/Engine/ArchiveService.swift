import Foundation

/// Runs a system tool with an argument array. No shell is involved, so names can't be interpreted as commands.
public enum SystemTool {
    public static func run(_ path: String, _ arguments: [String]) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw FileOperationError.toolFailed("\((path as NSString).lastPathComponent) couldn't finish (code \(process.terminationStatus)).")
        }
        return data
    }
}

/// Compress and expand ZIP files with macOS's own `ditto`, which keeps tags and resource forks.
public struct ArchiveService: Sendable {
    private let mutationGuard: MutationGuard
    private let run: @Sendable (String, [String]) throws -> Data

    public init(
        mutationGuard: MutationGuard = MutationGuard(),
        run: @escaping @Sendable (String, [String]) throws -> Data = { try SystemTool.run($0, $1) }
    ) {
        self.mutationGuard = mutationGuard
        self.run = run
    }

    public func compress(_ urls: [URL], in folder: URL) throws -> OperationBatch {
        try mutationGuard.validateDestinationFolder(folder)
        guard let first = urls.first else { return OperationBatch(title: "Compress", changes: []) }
        let manager = FileManager.default
        let work = try makeWorkFolder(beside: folder)
        defer { try? manager.removeItem(at: work) }
        let draft = work.appendingPathComponent("archive.zip")

        if urls.count == 1 {
            _ = try run("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", "--keepParent", first.path, draft.path])
        } else {
            // ditto takes one source, so gather the items first. On APFS these copies are clones and use no space.
            let bundle = work.appendingPathComponent("items")
            try manager.createDirectory(at: bundle, withIntermediateDirectories: false)
            for url in urls {
                let isFolder = UniqueName.isRealDirectory(url)
                try manager.copyItem(at: url, to: UniqueName.available(for: url.lastPathComponent, in: bundle, isDirectory: isFolder))
            }
            _ = try run("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", bundle.path, draft.path])
        }
        let name = urls.count == 1 ? first.lastPathComponent + ".zip" : "Archive.zip"
        let target = UniqueName.available(for: name, in: folder)
        try manager.moveItem(at: draft, to: target)
        return OperationBatch(title: "Compress", changes: [.created(target)])
    }

    /// Expands next to the archive: a lone top-level item lands directly, several go in a folder named after the archive.
    public func expand(_ archive: URL) throws -> OperationBatch {
        let folder = archive.deletingLastPathComponent()
        try mutationGuard.validateDestinationFolder(folder)
        let manager = FileManager.default
        let work = try makeWorkFolder(beside: folder)
        defer { try? manager.removeItem(at: work) }
        let out = work.appendingPathComponent("out")
        _ = try run("/usr/bin/ditto", ["-x", "-k", archive.path, out.path])

        let contents = try manager.contentsOfDirectory(at: out, includingPropertiesForKeys: nil, options: [])
            .filter { $0.lastPathComponent != "__MACOSX" }
        let source = contents.count == 1 ? contents[0] : out
        let name = contents.count == 1 ? contents[0].lastPathComponent : archive.deletingPathExtension().lastPathComponent
        let target = UniqueName.available(for: name, in: folder, isDirectory: UniqueName.isRealDirectory(source))
        try manager.moveItem(at: source, to: target)
        return OperationBatch(title: "Expand", changes: [.created(target)])
    }

    /// Hidden and beside the destination, so finishing is a same-volume rename and half-written results never show.
    private func makeWorkFolder(beside folder: URL) throws -> URL {
        let work = folder.appendingPathComponent(".cleardesk-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        return work
    }
}
