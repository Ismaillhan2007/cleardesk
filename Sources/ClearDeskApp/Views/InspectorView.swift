import AppKit
import ClearDeskCore
import SwiftUI

/// Get Info, docked to the window and following the selection.
struct InspectorView: View {
    let services: AppServices
    let model: BrowserModel

    var body: some View {
        let items = model.selectedItems
        if items.count > 1 {
            VStack(spacing: 8) {
                Image(systemName: "doc.on.doc").font(.largeTitle).foregroundStyle(.secondary)
                Text("\(items.count) items selected").font(.headline)
                SizeText(urls: items.map(\.url))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let item = items.first ?? model.folder.flatMap({ FileItem.load($0) }) {
            details(item)
        } else {
            Text("No selection").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func details(_ item: FileItem) -> some View {
        let canModify = services.mutationGuard.canModify(item.url)
        return Form {
            VStack(spacing: 8) {
                Image(nsImage: Thumbnails.shared.cachedPreview(for: item, size: services.preferences.iconSize) ?? Thumbnails.shared.icon(for: item))
                    .resizable()
                    .scaledToFit()
                    .frame(width: 96, height: 96)
                Text(item.displayName).font(.headline).multilineTextAlignment(.center).textSelection(.enabled)
            }
            .frame(maxWidth: .infinity)

            Section("General") {
                LabeledContent("Kind", value: item.kindDescription)
                LabeledContent("Size") { SizeText(urls: [item.url]) }
                LabeledContent("Where") { Text(item.url.deletingLastPathComponent().path).textSelection(.enabled) }
                LabeledContent("Created", value: item.createdAt.formatted(date: .abbreviated, time: .shortened))
                LabeledContent("Modified", value: item.modifiedAt.formatted(date: .abbreviated, time: .shortened))
                Toggle("Locked", isOn: Binding(get: { item.isLocked }, set: { services.setLocked($0, on: [item.url]) }))
                    .disabled(!canModify)
            }
            Section("Tags") {
                HStack(spacing: 8) {
                    ForEach(FinderTag.allCases) { tag in
                        let on = item.tags.contains(tag.rawValue)
                        Button {
                            services.setTags(on ? item.tags.filter { $0 != tag.rawValue } : item.tags + [tag.rawValue], on: [item.url])
                        } label: {
                            Image(systemName: on ? "checkmark.circle.fill" : "circle.fill").foregroundStyle(Color(nsColor: tag.color))
                        }
                        .buttonStyle(.plain)
                        .help(tag.rawValue)
                    }
                }
                .disabled(!canModify)
            }
            Section("Permissions") {
                let access = Access(item.url)
                LabeledContent("Owner", value: access.owner)
                LabeledContent("Group", value: access.group)
                LabeledContent("Access", value: access.mode)
            }
        }
        .formStyle(.grouped)
    }

    private struct Access {
        var owner = "—"
        var group = "—"
        var mode = "—"

        init(_ url: URL) {
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else { return }
            owner = attributes[.ownerAccountName] as? String ?? owner
            group = attributes[.groupOwnerAccountName] as? String ?? group
            if let bits = (attributes[.posixPermissions] as? NSNumber)?.intValue {
                mode = String((0..<9).map { bits & (1 << (8 - $0)) != 0 ? Array("rwx")[$0 % 3] : "-" })
            }
        }
    }
}

/// Folder sizes take time, so they are measured in the background and cancelled when the selection moves on.
private struct SizeText: View {
    let urls: [URL]
    @State private var text = "Calculating…"

    var body: some View {
        Text(text).task(id: urls) {
            text = "Calculating…"
            let urls = self.urls
            let work = Task.detached(priority: .utility) { () -> String in
                var bytes: Int64 = 0
                var count = 0
                for url in urls {
                    guard let item = FileItem.load(url) else { continue }
                    if item.isDirectory && !item.isSymbolicLink {
                        let measured = DirectoryLister.measure(url, isCancelled: { Task.isCancelled })
                        bytes += measured.bytes
                        count += measured.items
                    } else {
                        bytes += item.byteSize
                    }
                }
                let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
                return count > 0 ? "\(size) for \(count) items" : size
            }
            let result = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            if !Task.isCancelled { text = result }
        }
    }
}
