import AppKit
import ClearDeskCore
import Observation

/// The original ClearDesk feature: sweep the Desktop into the Vault, pin, restore, auto-sweep.
@MainActor
@Observable
final class DeskCenter {
    @ObservationIgnored private(set) var engine: FileVaultEngine?
    @ObservationIgnored weak var services: AppServices?
    @ObservationIgnored private var watcher: DesktopWatcher?
    @ObservationIgnored private var autoSweepTask: Task<Void, Never>?
    @ObservationIgnored private var settling: Set<String> = []

    private(set) var items: [DeskItem] = []
    private(set) var autoSweep = false
    private(set) var hasLoggedSweep = false

    var desktopCount: Int { items.filter { $0.location == .desktop }.count }
    var sweepableCount: Int { items.filter { $0.location == .desktop && !$0.isPinned && !$0.isSettling }.count }

    func start() {
        do {
            let engine = try FileVaultEngine()
            self.engine = engine
            autoSweep = engine.autoSweepEnabled
            refresh()
            let watcher = DesktopWatcher(desktopURL: engine.desktopURL) { [weak self] names in
                Task { @MainActor in self?.desktopChanged(settling: names) }
            }
            watcher.start()
            self.watcher = watcher
        } catch {
            services?.errorMessage = "Desktop sweeping is unavailable: \(error.localizedDescription)"
        }
    }

    func refresh() {
        guard let engine else { return }
        items = engine.listItems(settlingNames: settling)
        hasLoggedSweep = engine.canUndo
    }

    private func desktopChanged(settling names: Set<String>) {
        settling = names
        refresh()
        services?.fileSystemChanged()
        if autoSweep && names.isEmpty { scheduleAutoSweep() }
    }

    func isPinned(_ url: URL) -> Bool { items.contains { $0.isPinned && $0.url.path == url.path } }
    func isOnDesktop(_ url: URL) -> Bool { url.deletingLastPathComponent().path == engine?.desktopURL.path }
    func isInVault(_ url: URL) -> Bool { url.deletingLastPathComponent().path == engine?.vaultURL.path }

    func sweep() {
        run("Sweep") { engine in try engine.sweepDesktop(settlingNames: settling) }
        // A sweep is silent on screen when the Desktop isn't open, so say what happened.
        if let services, services.errorMessage == nil { services.showToast("Desktop swept into Vault") }
    }

    func moveToVault(_ urls: [URL]) {
        run("Move to Vault") { try $0.moveItemsToVault(urls) }
    }

    func restoreToDesktop(_ urls: [URL]) {
        guard let engine, let services else { return }
        let desktop = engine.desktopURL
        services.transfer(urls, to: desktop, kind: .move)
    }

    func togglePin(_ url: URL) {
        do {
            _ = try engine?.togglePin(fileName: url.lastPathComponent)
            refresh()
            services?.fileSystemChanged()
        } catch {
            services?.errorMessage = error.localizedDescription
        }
    }

    /// For sweeps made before the last quit; newer ones are on the normal ⌘Z stack.
    func undoLoggedSweep() {
        do {
            let count = try engine?.undoLastSweep() ?? 0
            services?.showToast(count == 1 ? "Restored 1 item" : "Restored \(count) items")
        } catch {
            services?.errorMessage = error.localizedDescription
        }
        refresh()
        services?.fileSystemChanged()
    }

    func setAutoSweep(_ enabled: Bool) {
        do {
            try engine?.setAutoSweepEnabled(enabled)
            autoSweep = enabled
            if enabled { scheduleAutoSweep() } else { autoSweepTask?.cancel() }
        } catch {
            services?.errorMessage = error.localizedDescription
        }
    }

    private func scheduleAutoSweep() {
        autoSweepTask?.cancel()
        autoSweepTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, let self, self.autoSweep, self.sweepableCount > 0 else { return }
            self.sweep()
        }
    }

    private func run(_ title: String, _ work: (FileVaultEngine) throws -> SweepBatch) {
        guard let engine, let services else { return }
        do {
            let batch = try work(engine)
            services.record(OperationBatch(title: title, changes: batch.moves.map {
                .moved(from: URL(fileURLWithPath: $0.sourcePath), to: URL(fileURLWithPath: $0.destinationPath))
            }))
        } catch {
            services.errorMessage = error.localizedDescription
            refresh()
            services.fileSystemChanged()
        }
    }
}
