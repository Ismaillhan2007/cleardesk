import AppKit
import ClearDeskCore
import SwiftUI

struct PathBar: View {
    let model: BrowserModel
    let folder: URL

    var body: some View {
        let trail = PathTrail.components(of: model.settings.mode == .columns ? model.targetFolder : folder)
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 2) {
                ForEach(trail, id: \.path) { url in
                    if url.path != "/" { Image(systemName: "chevron.right").font(.system(size: 8)).foregroundStyle(.tertiary) }
                    Crumb(model: model, url: url)
                }
            }
            .padding(.horizontal, 12)
        }
        .frame(height: 24)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private struct Crumb: View {
        let model: BrowserModel
        let url: URL
        @State private var isTargeted = false

        var body: some View {
            Button { model.go(to: url) } label: {
                HStack(spacing: 4) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 14, height: 14)
                    Text(BrowserLocation.at(url).title).font(.caption)
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 4).fill(isTargeted ? Color.accentColor.opacity(0.3) : Color.clear))
            }
            .buttonStyle(.plain)
            .dropDestination(for: URL.self) { urls, _ in
                model.drop(urls, into: url, modifiers: NSEvent.modifierFlags)
            } isTargeted: { isTargeted = $0 }
        }
    }
}

struct StatusBar: View {
    @Bindable var services: AppServices
    let model: BrowserModel

    var body: some View {
        ZStack {
            Text(summary).font(.caption).foregroundStyle(.secondary)
            if model.effectiveMode == .icons {
                HStack {
                    Spacer()
                    Slider(value: $services.preferences.iconSize, in: 32...192)
                        .controlSize(.mini)
                        .frame(width: 110)
                        .help("Icon size")
                }
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 24)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private var summary: String {
        let total = model.visibleItems.count
        var parts = [model.selection.isEmpty ? (total == 1 ? "1 item" : "\(total) items") : "\(model.selection.count) of \(total) selected"]
        if let folder = model.folder,
           let free = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage {
            parts.append("\(ByteCountFormatter.string(fromByteCount: free, countStyle: .file)) available")
        }
        return parts.joined(separator: ", ")
    }
}
