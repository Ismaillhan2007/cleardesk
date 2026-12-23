import AppKit
import ClearDeskCore
import SwiftUI

/// Icon view, and the strip at the bottom of gallery view.
struct IconGrid: NSViewRepresentable {
    let model: BrowserModel
    let groups: [FileGroup]
    let selection: Set<String>
    let iconSize: CGFloat
    let renamingPath: String?
    var horizontal = false

    func makeCoordinator() -> Coordinator { Coordinator(model) }

    func makeNSView(context: Context) -> NSScrollView {
        let layout = NSCollectionViewFlowLayout()
        layout.scrollDirection = horizontal ? .horizontal : .vertical
        layout.minimumInteritemSpacing = 8
        layout.minimumLineSpacing = 12
        layout.sectionInset = NSEdgeInsets(top: 12, left: 16, bottom: 16, right: 16)

        let grid = FileCollectionView()
        grid.model = model
        grid.collectionViewLayout = layout
        grid.isSelectable = true
        grid.allowsMultipleSelection = true
        grid.allowsEmptySelection = true
        grid.backgroundColors = [.clear]
        grid.register(IconCell.self, forItemWithIdentifier: IconCell.identifier)
        grid.register(GroupHeader.self, forSupplementaryViewOfKind: NSCollectionView.elementKindSectionHeader, withIdentifier: GroupHeader.identifier)
        grid.registerForDraggedTypes([.fileURL])
        grid.setDraggingSourceOperationMask([.copy, .move, .generic], forLocal: true)
        grid.setDraggingSourceOperationMask([.copy, .move, .generic, .delete], forLocal: false)

        let scroll = NSScrollView()
        scroll.documentView = grid
        scroll.hasVerticalScroller = !horizontal
        scroll.hasHorizontalScroller = horizontal
        scroll.drawsBackground = false
        context.coordinator.attach(grid, layout)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.update(groups: groups, selection: selection, iconSize: iconSize, renamingPath: renamingPath)
    }

    @MainActor
    final class Coordinator: NSObject, NSCollectionViewDelegate {
        private let model: BrowserModel
        private weak var grid: FileCollectionView?
        private weak var layout: NSCollectionViewFlowLayout?
        private var source: NSCollectionViewDiffableDataSource<String, String>?
        private var groups: [FileGroup] = []
        private var itemsByID: [String: FileItem] = [:]
        private var iconSize: CGFloat = 0
        private var location: BrowserLocation?
        private var isSyncing = false
        private let spring = SpringLoader()

        init(_ model: BrowserModel) { self.model = model }

        func attach(_ grid: FileCollectionView, _ layout: NSCollectionViewFlowLayout) {
            self.grid = grid
            self.layout = layout
            let source = NSCollectionViewDiffableDataSource<String, String>(collectionView: grid) { [weak self] grid, indexPath, id in
                let cell = grid.makeItem(withIdentifier: IconCell.identifier, for: indexPath)
                if let self, let cell = cell as? IconCell, let item = self.itemsByID[id] { self.fill(cell, item) }
                return cell
            }
            source.supplementaryViewProvider = { [weak self] grid, kind, indexPath in
                let view = grid.makeSupplementaryView(ofKind: kind, withIdentifier: GroupHeader.identifier, for: indexPath)
                guard let header = view as? GroupHeader else { return nil }
                if let self, self.groups.indices.contains(indexPath.section) {
                    header.label.stringValue = self.groups[indexPath.section].title
                }
                return header
            }
            self.source = source
            grid.delegate = self
        }

        private func fill(_ cell: IconCell, _ item: FileItem) {
            let detail = model.isSearching || model.folder == nil
                ? item.url.deletingLastPathComponent().lastPathComponent
                : (item.isBrowsable ? "" : item.formattedSize)
            cell.show(item, size: iconSize, detail: detail, pinned: model.services.desk.isPinned(item.url))
        }

        func update(groups: [FileGroup], selection: Set<String>, iconSize: CGFloat, renamingPath: String?) {
            guard let grid, let source, let layout else { return }
            if iconSize != self.iconSize {
                self.iconSize = iconSize
                layout.itemSize = IconCell.size(forIcon: iconSize)
                for case let cell as IconCell in grid.visibleItems() { if let item = cell.item { fill(cell, item) } }
            }
            if groups != self.groups {
                let changed = groups.flatMap(\.items).filter { itemsByID[$0.id] != nil && itemsByID[$0.id] != $0 }.map(\.id)
                // Glide within a folder; switch cleanly between folders.
                let animate = location == model.location && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                location = model.location
                self.groups = groups
                itemsByID = Dictionary(groups.flatMap(\.items).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                let titled = groups.contains { !$0.title.isEmpty }
                layout.headerReferenceSize = titled ? NSSize(width: 0, height: 28) : .zero
                layout.sectionHeadersPinToVisibleBounds = titled

                var snapshot = NSDiffableDataSourceSnapshot<String, String>()
                var seen: Set<String> = []
                for group in groups {
                    snapshot.appendSections([group.title])
                    snapshot.appendItems(group.items.map(\.id).filter { seen.insert($0).inserted }, toSection: group.title)
                }
                source.apply(snapshot, animatingDifferences: animate)
                for id in changed {
                    if let path = source.indexPath(for: id), let cell = grid.item(at: path) as? IconCell, let item = itemsByID[id] { fill(cell, item) }
                }
            }
            syncSelection(selection)
            if let renamingPath { rename(renamingPath) }
        }

        private func syncSelection(_ selection: Set<String>) {
            guard let grid, let source else { return }
            let wanted = Set(selection.compactMap { source.indexPath(for: $0) })
            guard wanted != grid.selectionIndexPaths else { return }
            isSyncing = true
            grid.selectionIndexPaths = wanted
            isSyncing = false
            if wanted.count == 1 { grid.scrollToItems(at: wanted, scrollPosition: .nearestHorizontalEdge.union(.nearestVerticalEdge)) }
        }

        private func rename(_ path: String) {
            // Next turn, so a just-inserted cell exists.
            DispatchQueue.main.async { [weak self] in
                guard let self, let grid = self.grid, let indexPath = self.source?.indexPath(for: path) else { return }
                grid.scrollToItems(at: [indexPath], scrollPosition: .nearestVerticalEdge)
                grid.layoutSubtreeIfNeeded()
                guard let cell = grid.item(at: indexPath) as? IconCell, let item = cell.item, !cell.name.isRenaming else { return }
                cell.name.beginRename(
                    selectingStem: (UniqueName.split(item.displayName, isDirectory: item.isBrowsable).stem as NSString).length,
                    commit: { [weak self] in self?.model.commitRename(path, to: $0) },
                    cancel: { [weak self] in self?.model.renamingPath = nil }
                )
            }
        }

        // MARK: Selection

        func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) { publishSelection() }
        func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) { publishSelection() }

        private func publishSelection() {
            guard !isSyncing, let grid, let source else { return }
            model.selection = Set(grid.selectionIndexPaths.compactMap { source.itemIdentifier(for: $0) })
        }

        // MARK: Drag and drop

        func collectionView(_ collectionView: NSCollectionView, canDragItemsAt indexPaths: Set<IndexPath>, with event: NSEvent) -> Bool { true }

        func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> (any NSPasteboardWriting)? {
            source?.itemIdentifier(for: indexPath).flatMap { itemsByID[$0]?.url as NSURL? }
        }

        func collectionView(
            _ collectionView: NSCollectionView,
            validateDrop info: any NSDraggingInfo,
            proposedIndexPath: AutoreleasingUnsafeMutablePointer<NSIndexPath>,
            dropOperation: UnsafeMutablePointer<NSCollectionView.DropOperation>
        ) -> NSDragOperation {
            let point = collectionView.convert(info.draggingLocation, from: nil)
            let hovered = collectionView.indexPathForItem(at: point)
            let urls = BrowserModel.fileURLs(on: info.draggingPasteboard)
            let modifiers = NSEvent.modifierFlags
            let copying = modifiers.contains(.option)

            if let hovered, let id = source?.itemIdentifier(for: hovered), let item = itemsByID[id], item.isBrowsable,
               model.canDrop(urls, into: item.url, copying: copying) {
                proposedIndexPath.pointee = hovered as NSIndexPath
                dropOperation.pointee = .on
                spring.hover(item.url) { [weak self] in self?.model.go(to: $0) }
                return operation(urls, item.url, modifiers)
            }
            spring.cancel()
            guard let folder = model.folder, !model.isSearching, model.canDrop(urls, into: folder, copying: copying) else { return [] }
            // Anywhere else means “into this folder”.
            proposedIndexPath.pointee = NSIndexPath(forItem: 0, inSection: 0)
            dropOperation.pointee = .before
            return operation(urls, folder, modifiers)
        }

        private func operation(_ urls: [URL], _ folder: URL, _ modifiers: NSEvent.ModifierFlags) -> NSDragOperation {
            model.services.dropKind(for: urls, into: folder, modifiers: modifiers) == .move ? .move : .copy
        }

        func collectionView(_ collectionView: NSCollectionView, acceptDrop info: any NSDraggingInfo, indexPath: IndexPath, dropOperation: NSCollectionView.DropOperation) -> Bool {
            spring.cancel()
            let urls = BrowserModel.fileURLs(on: info.draggingPasteboard)
            var target = model.folder
            if dropOperation == .on, let id = source?.itemIdentifier(for: indexPath) { target = itemsByID[id]?.url }
            guard let target else { return false }
            return model.drop(urls, into: target, modifiers: NSEvent.modifierFlags)
        }

        func collectionView(_ collectionView: NSCollectionView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, dragOperation operation: NSDragOperation) {
            spring.cancel()
            // Dropped on the Dock's Trash.
            if operation == .delete { model.services.trash(BrowserModel.fileURLs(on: session.draggingPasteboard)) }
        }
    }
}

final class FileCollectionView: NSCollectionView {
    weak var model: BrowserModel?
    private let keys = FileKeys()

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        guard event.clickCount == 2, let model, indexPathForItem(at: convert(event.locationInWindow, from: nil)) != nil else { return }
        model.open(model.selectedItems)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let model else { return nil }
        window?.makeFirstResponder(self)
        let hit = indexPathForItem(at: convert(event.locationInWindow, from: nil))
        if let hit {
            if !selectionIndexPaths.contains(hit), let cell = item(at: hit) as? IconCell, let clicked = cell.item { model.selection = [clicked.id] }
        } else {
            model.selection = []
        }
        return FileMenu.make(for: model)
    }

    override func keyDown(with event: NSEvent) {
        if let model, keys.handle(event, model: model, items: model.visibleItems, select: { model.selection = [$0.id] }) { return }
        super.keyDown(with: event)
    }

    // Edit menu, through the responder chain so text fields keep their own copy and paste.
    @objc func copy(_ sender: Any?) { model?.copySelection() }
    @objc func paste(_ sender: Any?) { model?.paste() }
}
