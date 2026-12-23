import AppKit
import ClearDeskCore
import Quartz
import SwiftUI

struct ColumnsView: View {
    let model: BrowserModel

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach(Array(model.columnTrail.enumerated()), id: \.element.path) { index, folder in
                        FileList(
                            model: model,
                            groups: [FileGroup(items: model.columnItems(for: folder))],
                            selection: selection(in: index),
                            sort: model.settings.sort,
                            renamingPath: model.renamingPath,
                            column: .init(index: index, folder: folder)
                        )
                        .frame(width: 230)
                        .id(folder.path)
                        Divider()
                    }
                    if let file = previewed {
                        FilePreview(url: file.url)
                            .frame(width: 300)
                            .id("preview")
                    }
                }
            }
            .onChange(of: model.columnTrail) {
                withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(model.columnTrail.last?.path, anchor: .trailing) }
            }
        }
    }

    /// Every column but the last highlights the folder that the next one shows.
    private func selection(in index: Int) -> Set<String> {
        index + 1 < model.columnTrail.count ? [model.columnTrail[index + 1].path] : model.selection
    }

    private var previewed: FileItem? {
        let chosen = model.selectedItems
        return chosen.count == 1 && !chosen[0].isBrowsable ? chosen[0] : nil
    }
}

struct GalleryView: View {
    let model: BrowserModel

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if let item = model.selectedItems.first ?? model.visibleItems.first {
                    FilePreview(url: item.url).padding(16)
                } else {
                    Color.clear
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            IconGrid(
                model: model, groups: model.groups, selection: model.selection,
                iconSize: 56, renamingPath: model.renamingPath, horizontal: true
            )
            .frame(height: 150)
        }
    }
}

/// Live Quick Look preview embedded in the window.
struct FilePreview: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> NSView {
        guard let preview = QLPreviewView(frame: .zero, style: .normal) else { return NSView() }
        preview.autostarts = false
        preview.shouldCloseWithWindow = true
        preview.previewItem = url as NSURL
        return preview
    }

    func updateNSView(_ view: NSView, context: Context) {
        guard let preview = view as? QLPreviewView, (preview.previewItem as? NSURL) as URL? != url else { return }
        preview.previewItem = url as NSURL
    }
}
