import AppKit
import ClearDeskCore
import SwiftUI

struct SidebarView: View {
    let services: AppServices
    let model: BrowserModel
    @State private var volumes: [Volume] = []

    var body: some View {
        List(selection: Binding<BrowserLocation?>(
            get: { model.location },
            set: { if let location = $0 { model.go(to: location) } }
        )) {
            Section("Favorites") {
                Label("Recents", systemImage: "clock").tag(BrowserLocation.recents)
                ForEach(services.favorites, id: \.path) { url in
                    FolderRow(model: model, url: url, title: BrowserLocation.at(url).title, symbol: symbol(for: url))
                        .contextMenu {
                            Button("Open in New Tab") { model.openTab(url) }
                            Button("Remove from Sidebar") { services.removeFavorite(url) }
                        }
                }
                .onMove { services.moveFavorites(from: $0, to: $1) }
            }

            Section("ClearDesk") {
                Label("Desktop & Vault", systemImage: "macwindow")
                    .badge(services.desk.desktopCount)
                    .tag(BrowserLocation.deskOverview)
                FolderRow(model: model, url: services.home.appendingPathComponent("DesktopVault"), title: "Vault", symbol: "archivebox")
                Label("Desk Folders", systemImage: "folder").tag(BrowserLocation.deskKind(.folder))
                Label("Desk Documents", systemImage: "doc.text").tag(BrowserLocation.deskKind(.document))
                Label("Desk Images", systemImage: "photo").tag(BrowserLocation.deskKind(.image))
            }

            Section("Locations") {
                if FileManager.default.fileExists(atPath: services.iCloudFolder.path) {
                    FolderRow(model: model, url: services.iCloudFolder, title: "iCloud Drive", symbol: "icloud")
                }
                ForEach(volumes) { volume in
                    HStack {
                        FolderRow(model: model, url: volume.url, title: volume.name, symbol: volume.isRemovable ? "externaldrive" : "internaldrive")
                        if volume.isRemovable {
                            Spacer()
                            Button { eject(volume) } label: { Image(systemName: "eject.fill") }
                                .buttonStyle(.plain)
                                .foregroundStyle(.secondary)
                                .help("Eject \(volume.name)")
                        }
                    }
                    .tag(BrowserLocation.at(volume.url))
                }
                FolderRow(model: model, url: services.trashFolder, title: "Trash", symbol: "trash")
                    .contextMenu { Button("Empty Trash…") { services.emptyTrash() } }
            }

            Section("Tags") {
                ForEach(FinderTag.allCases) { tag in
                    Label {
                        Text(tag.rawValue)
                    } icon: {
                        Image(systemName: "circle.fill").foregroundStyle(Color(nsColor: tag.color)).imageScale(.small)
                    }
                    .tag(BrowserLocation.tag(tag.rawValue))
                }
            }
        }
        .listStyle(.sidebar)
        .onAppear { volumes = Volume.mounted() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in volumes = Volume.mounted() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in volumes = Volume.mounted() }
    }

    private func symbol(for url: URL) -> String {
        if url.path == services.home.path { return "house" }
        switch url.lastPathComponent {
        case "Applications": return "square.grid.3x3"
        case "Desktop": return "menubar.dock.rectangle"
        case "Documents": return "doc"
        case "Downloads": return "arrow.down.circle"
        case "Pictures": return "photo"
        case "Movies": return "film"
        case "Music": return "music.note"
        default: return "folder"
        }
    }

    private func eject(_ volume: Volume) {
        do {
            if model.folder?.path.hasPrefix(volume.url.path) == true { model.go(to: services.home) }
            try NSWorkspace.shared.unmountAndEjectDevice(at: volume.url)
        } catch {
            services.errorMessage = "“\(volume.name)” couldn't be ejected: \(error.localizedDescription)"
        }
    }
}

struct Volume: Identifiable {
    let url: URL
    let name: String
    let isRemovable: Bool
    var id: String { url.path }

    static func mounted() -> [Volume] {
        let keys: [URLResourceKey] = [.volumeLocalizedNameKey, .volumeIsInternalKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        return urls.map { url in
            let values = try? url.resourceValues(forKeys: Set(keys))
            return Volume(
                url: url,
                name: values?.volumeLocalizedName ?? url.lastPathComponent,
                isRemovable: url.path != "/" && values?.volumeIsInternal != true
            )
        }
    }
}

/// Sidebar folder that accepts dropped files and opens if a drag lingers on it.
private struct FolderRow: View {
    let model: BrowserModel
    let url: URL
    let title: String
    let symbol: String
    @State private var isTargeted = false

    var body: some View {
        Label(title, systemImage: symbol)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .background(RoundedRectangle(cornerRadius: 5).fill(isTargeted ? Color.accentColor.opacity(0.3) : Color.clear))
            .dropDestination(for: URL.self) { urls, _ in
                model.drop(urls, into: url, modifiers: NSEvent.modifierFlags)
            } isTargeted: { isTargeted = $0 }
            .task(id: isTargeted) {
                guard isTargeted else { return }
                try? await Task.sleep(for: .milliseconds(900))
                if !Task.isCancelled { model.go(to: url) }
            }
            .tag(BrowserLocation.at(url))
    }
}
