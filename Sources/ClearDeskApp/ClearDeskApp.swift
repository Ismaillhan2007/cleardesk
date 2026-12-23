import AppKit
import ClearDeskCore
import SwiftUI

/// Identifies one browser window, so two windows can show the same folder.
struct WindowSeed: Codable, Hashable {
    var id = UUID()
    var location: BrowserLocation
}

@main
struct ClearDeskApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    private let services = AppServices.shared

    var body: some Scene {
        WindowGroup("ClearDesk", for: WindowSeed.self) { $seed in
            BrowserWindow(services: services, start: seed.location)
                .frame(minWidth: 760, minHeight: 460)
        } defaultValue: {
            WindowSeed(location: .at(AppServices.shared.home))
        }
        .defaultSize(width: 1080, height: 680)
        .windowToolbarStyle(.unified)
        .commands { BrowserCommands(services: services) }

        Settings { SettingsView(services: services) }

        MenuBarExtra {
            MenuBarContent(services: services)
        } label: {
            Label("ClearDesk", systemImage: services.desk.desktopCount == 0 ? "checkmark.circle" : "menubar.dock.rectangle")
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // `swift run` starts a bare executable; this gives it a Dock icon and menu bar like the bundled app.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        AppServices.shared.startIndexing()
    }

    func applicationWillTerminate(_ notification: Notification) { AppServices.shared.savePreferences() }

    /// Folders dropped on the Dock icon or sent with “Open With”.
    func application(_ application: NSApplication, open urls: [URL]) {
        let services = AppServices.shared
        for url in urls where url.isFileURL {
            let folder = FileItem.load(url)?.isBrowsable == true ? url : url.deletingLastPathComponent()
            if let open = services.openWindow { open(.at(folder)) } else { services.launchRequests.append(.at(folder)) }
        }
    }
}

private struct MenuBarContent: View {
    let services: AppServices

    var body: some View {
        let desk = services.desk
        Text(desk.desktopCount == 0 ? "Desktop is clean" : "\(desk.desktopCount) on Desktop")
        Button("Sweep Desktop (\(desk.sweepableCount))") { desk.sweep() }
            .disabled(desk.sweepableCount == 0)
        if services.undoTitle == nil && desk.hasLoggedSweep {
            Button("Undo Last Sweep") { desk.undoLoggedSweep() }
        }
        Divider()
        Button("New ClearDesk Window") {
            NSApp.activate(ignoringOtherApps: true)
            services.openWindow?(.at(services.home))
        }
        Button("Quit ClearDesk") { NSApp.terminate(nil) }
    }
}

struct SettingsView: View {
    @Bindable var services: AppServices

    var body: some View {
        Form {
            Section("Browsing") {
                Toggle("Show hidden files", isOn: $services.preferences.showHiddenFiles)
                Toggle("Show path bar", isOn: $services.preferences.showPathBar)
                Toggle("Show status bar", isOn: $services.preferences.showStatusBar)
                Picker("New folders open as", selection: $services.preferences.defaultView.mode) {
                    ForEach(ViewMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
            }
            Section("Desktop") {
                Toggle("Sweep the Desktop automatically", isOn: Binding(
                    get: { services.desk.autoSweep },
                    set: { services.desk.setAutoSweep($0) }
                ))
            }
            Section("Permissions") {
                Text("ClearDesk needs Full Disk Access to show the Trash and other protected folders.")
                    .foregroundStyle(.secondary)
                Button("Open Full Disk Access Settings…") { SystemSettings.openFullDiskAccess() }
            }
        }
        .formStyle(.grouped)
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
    }
}

enum SystemSettings {
    static func openFullDiskAccess() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") { NSWorkspace.shared.open(url) }
    }
}
