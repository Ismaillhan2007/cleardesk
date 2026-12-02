import AppKit
import ClearDeskCore
import SwiftUI

struct FileGridView: View {
    @Bindable var viewModel: ClearDeskViewModel

    private let columns = [
        GridItem(.adaptive(minimum: 118, maximum: 140), spacing: 16, alignment: .top)
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if viewModel.isSearching {
                    sectionBlock(
                        title: "Search Results",
                        emptyText: "No matching files or folders",
                        items: viewModel.filteredItems,
                        showParentSubtitle: true
                    )
                } else if viewModel.isInsideFolder {
                    breadcrumbBar
                    sectionBlock(
                        title: viewModel.navigationTitleText,
                        emptyText: "This folder is empty",
                        items: viewModel.currentFolderItems,
                        showParentSubtitle: false
                    )
                } else if viewModel.selectedSection == .all {
                    let desktopItems = viewModel.filteredItems.filter { $0.location == .desktop }
                    let vaultItems = viewModel.filteredItems.filter { $0.location == .vault }

                    sectionBlock(title: "On Desktop", emptyText: "Desktop is clean", items: desktopItems, showParentSubtitle: false)
                    Divider()
                    sectionBlock(title: "In Vault", emptyText: "Swept items appear here", items: vaultItems, showParentSubtitle: false)
                } else {
                    sectionBlock(
                        title: viewModel.selectedSection.rawValue,
                        emptyText: "No items",
                        items: viewModel.filteredItems,
                        showParentSubtitle: false
                    )
                }
            }
            .padding(24)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            viewModel.clearSelection()
        }
        .contextMenu {
            Button("New Folder") {
                viewModel.beginNewFolder()
            }
            if !viewModel.visibleItems.isEmpty {
                Button("Select All") {
                    viewModel.selectAllVisible()
                }
            }
            if viewModel.canUndo {
                Divider()
                Button("Undo Last Move") {
                    viewModel.undoLastSweep()
                }
            }
        }
        .onKeyPress(.space) {
            if let item = viewModel.primarySelectedItem {
                viewModel.quickLook(item)
                return .handled
            }
            return .ignored
        }
        .onKeyPress(.delete) {
            let targets = viewModel.selectedItems
            if !targets.isEmpty {
                viewModel.deleteItems(targets)
                return .handled
            }
            return .ignored
        }
    }

    private var breadcrumbBar: some View {
        HStack(spacing: 6) {
            Button(viewModel.selectedSection.rawValue) {
                viewModel.navigateToBreadcrumb(index: -1)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)

            ForEach(Array(viewModel.folderStack.enumerated()), id: \.offset) { idx, folderURL in
                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)

                let isLast = (idx == viewModel.folderStack.count - 1)
                BreadcrumbDropButton(
                    title: folderURL.lastPathComponent,
                    isLast: isLast,
                    onTap: { viewModel.navigateToBreadcrumb(index: idx) },
                    onDropPayload: { payload in
                        guard !isLast else { return false }
                        return viewModel.moveItemsByPayload(
                            payload,
                            intoFolderURL: folderURL,
                            folderDisplayName: folderURL.lastPathComponent
                        )
                    }
                )
            }

            Spacer()

            if viewModel.selectedItemIDs.count > 1 {
                Text("\(viewModel.selectedItemIDs.count) selected")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .font(.callout)
    }

    @ViewBuilder
    private func sectionBlock(title: String, emptyText: String, items: [DeskItem], showParentSubtitle: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                if !viewModel.isInsideFolder && viewModel.selectedItemIDs.count > 1 {
                    Text("\(viewModel.selectedItemIDs.count) selected")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if !items.isEmpty {
                    Text("\(items.count)")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .monospacedDigit()
                }
            }

            if items.isEmpty {
                Text(emptyText)
                    .font(.callout)
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
                    .background(
                        RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4]))
                            .foregroundStyle(.quaternary)
                    )
            } else {
                LazyVGrid(columns: columns, spacing: 16) {
                    ForEach(items) { item in
                        let actionBatch = viewModel.itemsForAction(clickedItem: item)
                        DeskItemTile(
                            item: item,
                            isSelected: viewModel.selectedItemIDs.contains(item.id),
                            showParentSubtitle: showParentSubtitle,
                            dragPayload: viewModel.dragPayload(for: item),
                            dragCount: viewModel.dragCount(for: item),
                            actionBatch: actionBatch,
                            targetFolders: viewModel.availableTargetFolders(for: actionBatch),
                            onSelect: { modifiers in viewModel.handleItemClick(item, modifiers: modifiers) },
                            onOpen: { viewModel.openItems(actionBatch) },
                            onQuickLook: { viewModel.quickLook(item) },
                            onReveal: { viewModel.revealInFinder(item) },
                            onRename: { viewModel.beginRename(item) },
                            onMoveToVault: { viewModel.moveItemsToVault(actionBatch) },
                            onRestore: { viewModel.restoreItemsToDesktop(actionBatch) },
                            onTogglePin: { viewModel.togglePin(item) },
                            onMoveIntoFolder: { folder in viewModel.moveItems(actionBatch, into: folder) },
                            onDropPayloadIntoFolder: { payload in
                                viewModel.moveItemsByPayload(
                                    payload,
                                    intoFolderURL: item.url,
                                    folderDisplayName: item.name
                                )
                            },
                            onDelete: { viewModel.deleteItems(actionBatch) }
                        )
                    }
                }
            }
        }
    }
}

private struct BreadcrumbDropButton: View {
    let title: String
    let isLast: Bool
    let onTap: () -> Void
    let onDropPayload: (String) -> Bool

    @State private var isDropTargeted = false

    var body: some View {
        Button(title, action: onTap)
            .buttonStyle(.plain)
            .fontWeight(isLast ? .medium : .regular)
            .foregroundStyle(isLast ? .primary : .secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(isDropTargeted ? Color.accentColor.opacity(0.2) : Color.clear)
            )
            .dropDestination(for: String.self) { payloads, _ in
                guard !isLast, let first = payloads.first else { return false }
                return onDropPayload(first)
            } isTargeted: { targeted in
                if !isLast {
                    isDropTargeted = targeted
                }
            }
    }
}

private struct DeskItemTile: View {
    let item: DeskItem
    let isSelected: Bool
    let showParentSubtitle: Bool
    let dragPayload: String
    let dragCount: Int
    let actionBatch: [DeskItem]
    let targetFolders: [DeskItem]
    let onSelect: (NSEvent.ModifierFlags) -> Void
    let onOpen: () -> Void
    let onQuickLook: () -> Void
    let onReveal: () -> Void
    let onRename: () -> Void
    let onMoveToVault: () -> Void
    let onRestore: () -> Void
    let onTogglePin: () -> Void
    let onMoveIntoFolder: (DeskItem) -> Void
    let onDropPayloadIntoFolder: (String) -> Bool
    let onDelete: () -> Void

    @State private var isDropTargeted = false

    private var acceptsDrops: Bool {
        item.kind == .folder && !item.isPackage
    }

    private var isMultiBatch: Bool {
        actionBatch.count > 1
    }

    var body: some View {
        VStack(spacing: 6) {
            ZStack(alignment: .topTrailing) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: item.url.path))
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 56, height: 56)
                    .opacity(item.isSettling ? 0.5 : 1.0)

                if item.isPinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(.tint)
                        .padding(4)
                        .background(.regularMaterial, in: Circle())
                        .offset(x: 4, y: -2)
                }
            }

            Text(item.name)
                .font(.caption)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .foregroundStyle(isSelected ? .white : .primary)
                .background(
                    RoundedRectangle(cornerRadius: 4)
                        .fill(isSelected ? Color.accentColor : Color.clear)
                )

            Text(subtitleText)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(8)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(
                    isDropTargeted
                        ? Color.accentColor.opacity(0.22)
                        : (isSelected ? Color.accentColor.opacity(0.12) : Color.clear)
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(isDropTargeted ? Color.accentColor : Color.clear, lineWidth: 2)
        )
        .contentShape(Rectangle())
        .draggable(dragPayload) {
            ZStack(alignment: .topTrailing) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: item.url.path))
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 52, height: 52)
                    .padding(6)

                if dragCount > 1 {
                    Text("\(dragCount)")
                        .font(.caption2.bold())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.accentColor, in: Capsule())
                }
            }
        }
        .dropDestination(for: String.self) { payloads, _ in
            guard acceptsDrops, let first = payloads.first else {
                return false
            }
            return onDropPayloadIntoFolder(first)
        } isTargeted: { targeted in
            if acceptsDrops {
                isDropTargeted = targeted
            }
        }
        .onTapGesture(count: 2) {
            onOpen()
        }
        .onTapGesture(count: 1) {
            onSelect(NSEvent.modifierFlags)
        }
        .contextMenu {
            Button(isMultiBatch ? "Open (\(actionBatch.count) Items)" : "Open", action: onOpen)
            if !isMultiBatch {
                Button("Quick Look", action: onQuickLook)
                Button("Reveal in Finder", action: onReveal)
                Button("Rename…", action: onRename)
            }

            if !targetFolders.isEmpty {
                Divider()
                Menu(isMultiBatch ? "Move \(actionBatch.count) Items to Folder" : "Move to Folder") {
                    ForEach(targetFolders) { folder in
                        Button {
                            onMoveIntoFolder(folder)
                        } label: {
                            Label(
                                "\(folder.name) (\(folder.location == .desktop ? "Desktop" : "Vault"))",
                                systemImage: "folder"
                            )
                        }
                    }
                }
            }

            let hasTopLevelDesktop = actionBatch.contains { $0.location == .desktop && $0.relativeParentPath == nil && !$0.isSettling }
            let hasTopLevelVault = actionBatch.contains { $0.location == .vault && $0.relativeParentPath == nil }

            if hasTopLevelDesktop || hasTopLevelVault {
                Divider()
                if hasTopLevelDesktop {
                    Button(isMultiBatch ? "Move to Vault" : "Move to Vault", action: onMoveToVault)
                    if !isMultiBatch {
                        Button(item.isPinned ? "Unpin from Desktop" : "Pin to Desktop", action: onTogglePin)
                    }
                }
                if hasTopLevelVault {
                    Button(isMultiBatch ? "Restore to Desktop" : "Restore to Desktop", action: onRestore)
                }
            }

            Divider()
            Button(
                isMultiBatch ? "Move \(actionBatch.count) Items to Trash" : "Move to Trash",
                role: .destructive,
                action: onDelete
            )
        }
    }

    private var subtitleText: String {
        if item.isSettling {
            return "Syncing…"
        }
        if showParentSubtitle, let parent = item.relativeParentPath {
            return "in \(parent)"
        }
        return item.formattedSize
    }
}
