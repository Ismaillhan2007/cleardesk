import AppKit
import ClearDeskCore
import SwiftUI

/// List view with expandable folders. With `column` set, it is one pane of column view instead.
struct FileList: NSViewRepresentable {
    struct Column: Equatable {
        let index: Int
        let folder: URL
    }

    let model: BrowserModel
    let groups: [FileGroup]
    let selection: Set<String>
    let sort: FileSortOrder
    let renamingPath: String?
    var column: Column?

    func makeCoordinator() -> Coordinator { Coordinator(model, column) }

    func makeNSView(context: Context) -> NSScrollView {
        let table = FileOutlineView()
        table.model = model
        table.column = column
        table.style = column == nil ? .inset : .plain
        table.rowHeight = 24
        table.allowsMultipleSelection = true
        table.allowsEmptySelection = true
        table.usesAlternatingRowBackgroundColors = column == nil
        table.autoresizesOutlineColumn = false
        table.backgroundColor = column == nil ? .controlBackgroundColor : .clear
        table.registerForDraggedTypes([.fileURL])
        table.setDraggingSourceOperationMask([.copy, .move, .generic], forLocal: true)
        table.setDraggingSourceOperationMask([.copy, .move, .generic, .delete], forLocal: false)

        for spec in ColumnSpec.all where column == nil || spec == .name {
            let tableColumn = NSTableColumn(identifier: spec.identifier)
            tableColumn.title = spec.title
            tableColumn.width = spec.width
            tableColumn.minWidth = 60
            if column == nil { tableColumn.sortDescriptorPrototype = NSSortDescriptor(key: spec.sortKey.rawValue, ascending: true) }
            table.addTableColumn(tableColumn)
            if spec == .name { table.outlineTableColumn = tableColumn }
        }
        if column != nil {
            table.headerView = nil
            table.indentationPerLevel = 0
            table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        } else {
            table.autosaveName = "ClearDeskList"
            table.autosaveTableColumns = true
        }

        let coordinator = context.coordinator
        table.target = coordinator
        table.doubleAction = #selector(Coordinator.doubleClicked)
        table.dataSource = coordinator
        table.delegate = coordinator
        coordinator.table = table

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = column == nil
        scroll.drawsBackground = column == nil
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.update(groups: groups, selection: selection, sort: sort, renamingPath: renamingPath)
    }

    struct ColumnSpec: Equatable {
        let title: String
        let width: CGFloat
        let sortKey: SortKey
        var identifier: NSUserInterfaceItemIdentifier { NSUserInterfaceItemIdentifier(sortKey.rawValue) }

        static let name = ColumnSpec(title: "Name", width: 320, sortKey: .name)
        static let all = [
            name,
            ColumnSpec(title: "Date Modified", width: 160, sortKey: .dateModified),
            ColumnSpec(title: "Size", width: 80, sortKey: .size),
            ColumnSpec(title: "Kind", width: 150, sortKey: .kind),
            ColumnSpec(title: "Date Added", width: 160, sortKey: .dateAdded),
            ColumnSpec(title: "Tags", width: 60, sortKey: .tags)
        ]
    }

    /// Outline views track rows by object, so each path keeps one node for as long as it is shown.
    final class Node: NSObject {
        let id: String
        var item: FileItem?
        var children: [Node]?
        init(id: String, item: FileItem?) {
            self.id = id
            self.item = item
        }
        var isHeader: Bool { item == nil }
    }

    @MainActor
    final class Coordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
        private let model: BrowserModel
        private let column: Column?
        weak var table: FileOutlineView?
        private var groups: [FileGroup] = []
        private var roots: [Node] = []
        private var nodes: [String: Node] = [:]
        private var location: BrowserLocation?
        private var sort = FileSortOrder()
        private var isSyncing = false
        private let spring = SpringLoader()

        init(_ model: BrowserModel, _ column: Column?) {
            self.model = model
            self.column = column
        }

        // MARK: Updating

        func update(groups: [FileGroup], selection: Set<String>, sort: FileSortOrder, renamingPath: String?) {
            guard let table else { return }
            if sort != self.sort || groups != self.groups {
                let sameFolder = location == model.location
                let resorted = sort != self.sort
                location = model.location
                self.sort = sort
                self.groups = groups
                showSortArrow()
                isSyncing = true
                rebuild(animated: sameFolder && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
                refreshExpanded(resorted: resorted)
                isSyncing = false
            }
            syncSelection(selection)
            if let renamingPath, nodes[renamingPath] != nil { rename(renamingPath) }
            _ = table
        }

        private func rebuild(animated: Bool) {
            guard let table else { return }
            var next: [Node] = []
            var seen: Set<String> = []
            for group in groups {
                if !group.title.isEmpty { next.append(node("header:" + group.title, nil)) }
                for item in group.items where seen.insert(item.id).inserted { next.append(node(item.id, item)) }
            }
            let difference = next.map(\.id).difference(from: roots.map(\.id))
            roots = next
            let live = Set(next.map(\.id))
            nodes = nodes.filter { live.contains($0.key) || isUnderExpandedNode($0.value) }

            guard animated, difference.count > 0, difference.count < 200 else {
                if difference.count > 0 { table.reloadData() } else { refreshVisibleRows() }
                return
            }
            var removed = IndexSet()
            var inserted = IndexSet()
            for change in difference {
                switch change {
                case .remove(let offset, _, _): removed.insert(offset)
                case .insert(let offset, _, _): inserted.insert(offset)
                }
            }
            table.beginUpdates()
            table.removeItems(at: removed, inParent: nil, withAnimation: [.effectFade, .slideUp])
            table.insertItems(at: inserted, inParent: nil, withAnimation: [.effectFade, .slideDown])
            table.endUpdates()
            refreshVisibleRows()
        }

        private func isUnderExpandedNode(_ node: Node) -> Bool {
            let parent = (node.id as NSString).deletingLastPathComponent
            guard let owner = nodes[parent], let table else { return false }
            return table.isItemExpanded(owner)
        }

        private func node(_ id: String, _ item: FileItem?) -> Node {
            if let existing = nodes[id] {
                existing.item = item
                return existing
            }
            let fresh = Node(id: id, item: item)
            nodes[id] = fresh
            return fresh
        }

        /// Re-reads folders that are open inside the list.
        private func refreshExpanded(resorted: Bool) {
            guard let table else { return }
            for row in stride(from: table.numberOfRows - 1, through: 0, by: -1) {
                guard let node = table.item(atRow: row) as? Node, table.isItemExpanded(node) else { continue }
                let before = node.children?.map(\.id)
                loadChildren(node)
                if resorted || before != node.children?.map(\.id) { table.reloadItem(node, reloadChildren: true) }
            }
        }

        private func loadChildren(_ node: Node) {
            guard let item = node.item else { return }
            let found = (try? DirectoryLister.list(item.url, showHidden: model.services.preferences.showHiddenFiles)) ?? []
            node.children = sort.sorted(found).map { self.node($0.id, $0) }
        }

        private func refreshVisibleRows() {
            guard let table else { return }
            let rows = table.rows(in: table.visibleRect)
            guard rows.length > 0 else { return }
            for row in rows.location..<(rows.location + rows.length) {
                for index in 0..<table.numberOfColumns {
                    if let cell = table.view(atColumn: index, row: row, makeIfNecessary: false) as? ListCell,
                       let item = (table.item(atRow: row) as? Node)?.item { cell.show(item) }
                }
            }
        }

        private func syncSelection(_ selection: Set<String>) {
            guard let table else { return }
            var rows = IndexSet()
            for id in selection {
                guard let node = nodes[id] else { continue }
                let row = table.row(forItem: node)
                if row >= 0 { rows.insert(row) }
            }
            guard rows != table.selectedRowIndexes else { return }
            isSyncing = true
            table.selectRowIndexes(rows, byExtendingSelection: false)
            isSyncing = false
            if rows.count == 1, let row = rows.first { table.scrollRowToVisible(row) }
        }

        private func rename(_ path: String) {
            DispatchQueue.main.async { [weak self] in
                guard let self, let table = self.table, let node = self.nodes[path], let item = node.item else { return }
                let row = table.row(forItem: node)
                guard row >= 0 else { return }
                table.scrollRowToVisible(row)
                let nameColumn = table.column(withIdentifier: ColumnSpec.name.identifier)
                guard nameColumn >= 0, let cell = table.view(atColumn: nameColumn, row: row, makeIfNecessary: true) as? ListCell, !cell.name.isRenaming else { return }
                cell.name.beginRename(
                    selectingStem: (UniqueName.split(item.displayName, isDirectory: item.isBrowsable).stem as NSString).length,
                    commit: { [weak self] in self?.model.commitRename(path, to: $0) },
                    cancel: { [weak self] in self?.model.renamingPath = nil }
                )
            }
        }

        var shownItems: [FileItem] {
            guard let table else { return [] }
            return (0..<table.numberOfRows).compactMap { (table.item(atRow: $0) as? Node)?.item }
        }

        @objc func doubleClicked() {
            guard let table, table.clickedRow >= 0 else { return }
            model.open(model.selectedItems)
        }

        // MARK: Data

        func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
            guard let node = item as? Node else { return roots.count }
            if node.children == nil { loadChildren(node) }
            return node.children?.count ?? 0
        }

        func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
            (item as? Node)?.children?[index] ?? roots[index]
        }

        func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
            column == nil && !model.isSearching && (item as? Node)?.item?.isBrowsable == true
        }

        func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool { (item as? Node)?.isHeader == true }
        func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool { (item as? Node)?.isHeader == false }

        func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
            guard let node = item as? Node else { return nil }
            guard let item = node.item else {
                let label = NSTextField(labelWithString: String(node.id.dropFirst("header:".count)))
                label.font = .systemFont(ofSize: 11, weight: .semibold)
                label.textColor = .secondaryLabelColor
                return label
            }
            guard let tableColumn, let key = SortKey(rawValue: tableColumn.identifier.rawValue) else { return nil }
            let cell = outlineView.makeView(withIdentifier: tableColumn.identifier, owner: nil) as? ListCell
                ?? ListCell(key: key, showsChevron: column != nil)
            cell.show(item)
            return cell
        }

        func outlineView(_ outlineView: NSOutlineView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
            guard !isSyncing, let first = outlineView.sortDescriptors.first, let key = first.key.flatMap(SortKey.init(rawValue:)) else { return }
            model.settings.sort = FileSortOrder(key: key, ascending: first.ascending, foldersFirst: sort.foldersFirst)
        }

        private func showSortArrow() {
            guard column == nil, let table else { return }
            let current = table.sortDescriptors.first
            guard current?.key != sort.key.rawValue || current?.ascending != sort.ascending else { return }
            isSyncing = true
            table.sortDescriptors = [NSSortDescriptor(key: sort.key.rawValue, ascending: sort.ascending)]
            isSyncing = false
        }

        func outlineViewSelectionDidChange(_ notification: Notification) {
            guard !isSyncing, let table else { return }
            let paths = Set(table.selectedRowIndexes.compactMap { (table.item(atRow: $0) as? Node)?.item?.id })
            if let column { model.selectInColumn(column.index, paths: paths) } else { model.selection = paths }
        }

        func outlineViewItemDidExpand(_ notification: Notification) { expansionChanged(notification, true) }
        func outlineViewItemDidCollapse(_ notification: Notification) { expansionChanged(notification, false) }

        private func expansionChanged(_ notification: Notification, _ expanded: Bool) {
            guard let node = notification.userInfo?["NSObject"] as? Node, let item = node.item else { return }
            // Forget contents on collapse so the next expand reads fresh.
            if !expanded { node.children = nil }
            model.setExpanded(item.url, expanded)
        }

        // MARK: Drag and drop

        func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> (any NSPasteboardWriting)? {
            (item as? Node)?.item?.url as NSURL?
        }

        func outlineView(_ outlineView: NSOutlineView, validateDrop info: any NSDraggingInfo, proposedItem item: Any?, proposedChildIndex index: Int) -> NSDragOperation {
            let urls = BrowserModel.fileURLs(on: info.draggingPasteboard)
            let modifiers = NSEvent.modifierFlags
            let copying = modifiers.contains(.option)
            if let node = item as? Node, let hovered = node.item, hovered.isBrowsable, model.canDrop(urls, into: hovered.url, copying: copying) {
                outlineView.setDropItem(node, dropChildIndex: NSOutlineViewDropOnItemIndex)
                if column == nil { spring.hover(hovered.url) { _ in outlineView.animator().expandItem(node) } }
                return operation(urls, hovered.url, modifiers)
            }
            spring.cancel()
            guard let folder = dropFolder, !model.isSearching, model.canDrop(urls, into: folder, copying: copying) else { return [] }
            outlineView.setDropItem(nil, dropChildIndex: NSOutlineViewDropOnItemIndex)
            return operation(urls, folder, modifiers)
        }

        private var dropFolder: URL? { column?.folder ?? model.folder }

        private func operation(_ urls: [URL], _ folder: URL, _ modifiers: NSEvent.ModifierFlags) -> NSDragOperation {
            model.services.dropKind(for: urls, into: folder, modifiers: modifiers) == .move ? .move : .copy
        }

        func outlineView(_ outlineView: NSOutlineView, acceptDrop info: any NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
            spring.cancel()
            guard let target = (item as? Node)?.item?.url ?? dropFolder else { return false }
            return model.drop(BrowserModel.fileURLs(on: info.draggingPasteboard), into: target, modifiers: NSEvent.modifierFlags)
        }

        func outlineView(_ outlineView: NSOutlineView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            spring.cancel()
            if operation == .delete { model.services.trash(BrowserModel.fileURLs(on: session.draggingPasteboard)) }
        }
    }
}

final class ListCell: NSTableCellView {
    private let key: SortKey
    let name = NameField.make()
    private let icon = NSImageView()
    private let dots = NSTextField(labelWithString: "")

    init(key: SortKey, showsChevron: Bool) {
        self.key = key
        super.init(frame: .zero)
        identifier = NSUserInterfaceItemIdentifier(key.rawValue)
        name.font = .systemFont(ofSize: 13)
        addSubview(name)
        textField = name
        var constraints = [name.centerYAnchor.constraint(equalTo: centerYAnchor)]

        if key == .name {
            icon.unregisterDraggedTypes()
            icon.translatesAutoresizingMaskIntoConstraints = false
            dots.translatesAutoresizingMaskIntoConstraints = false
            addSubview(icon)
            addSubview(dots)
            let chevron = NSImageView()
            chevron.translatesAutoresizingMaskIntoConstraints = false
            chevron.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)
            chevron.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
            chevron.contentTintColor = .tertiaryLabelColor
            addSubview(chevron)
            self.chevron = showsChevron ? chevron : nil
            chevron.isHidden = true
            name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            constraints += [
                icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
                icon.centerYAnchor.constraint(equalTo: centerYAnchor),
                icon.widthAnchor.constraint(equalToConstant: 18),
                icon.heightAnchor.constraint(equalToConstant: 18),
                name.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
                dots.leadingAnchor.constraint(equalTo: name.trailingAnchor, constant: 4),
                dots.centerYAnchor.constraint(equalTo: centerYAnchor),
                chevron.leadingAnchor.constraint(greaterThanOrEqualTo: dots.trailingAnchor, constant: 4),
                chevron.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
                chevron.centerYAnchor.constraint(equalTo: centerYAnchor)
            ]
        } else {
            name.textColor = .secondaryLabelColor
            if key == .size { name.alignment = .right }
            constraints += [
                name.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
                name.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2)
            ]
        }
        NSLayoutConstraint.activate(constraints)
    }

    private var chevron: NSImageView?

    required init?(coder: NSCoder) { nil }

    func show(_ item: FileItem) {
        switch key {
        case .name:
            if !name.isRenaming { name.stringValue = item.displayName }
            name.toolTip = item.url.path
            icon.image = Thumbnails.shared.icon(for: item)
            icon.alphaValue = item.isHidden ? 0.5 : 1
            dots.attributedStringValue = FinderTag.dots(item.tags)
            chevron?.isHidden = !item.isBrowsable
        case .dateModified: name.stringValue = Self.date(item.modifiedAt)
        case .dateCreated: name.stringValue = Self.date(item.createdAt)
        case .dateAdded: name.stringValue = Self.date(item.addedAt)
        case .size: name.stringValue = item.formattedSize
        case .kind: name.stringValue = item.kindDescription
        case .tags: name.attributedStringValue = FinderTag.dots(item.tags)
        }
    }

    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.doesRelativeDateFormatting = true
        return formatter
    }()

    private static func date(_ date: Date) -> String { date == .distantPast ? "--" : formatter.string(from: date) }
}

final class FileOutlineView: NSOutlineView {
    weak var model: BrowserModel?
    var column: FileList.Column?
    private let keys = FileKeys()

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let model else { return nil }
        window?.makeFirstResponder(self)
        let row = row(at: convert(event.locationInWindow, from: nil))
        if row >= 0, let item = (item(atRow: row) as? FileList.Node)?.item {
            if !selectedRowIndexes.contains(row) { choose(item) }
        } else {
            choose(nil)
        }
        return FileMenu.make(for: model)
    }

    private func choose(_ item: FileItem?) {
        let paths = item.map { Set([$0.id]) } ?? []
        if let column { model?.selectInColumn(column.index, paths: paths) } else { model?.selection = paths }
    }

    override func keyDown(with event: NSEvent) {
        guard let model else { return super.keyDown(with: event) }
        // ← and → move between columns; in a list they collapse and expand, which AppKit already does.
        if let column, event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
            if event.keyCode == 123, column.index > 0 {
                model.selectInColumn(column.index - 1, paths: [column.folder.path])
                focusColumn(column.index - 1)
                return
            }
            if event.keyCode == 124, model.columnTrail.count > column.index + 1 {
                let next = model.columnTrail[column.index + 1]
                if let first = model.columnItems(for: next).first {
                    model.selectInColumn(column.index + 1, paths: [first.id])
                    focusColumn(column.index + 1)
                }
                return
            }
        }
        let items = (delegate as? FileList.Coordinator)?.shownItems ?? []
        if keys.handle(event, model: model, items: items, select: { choose($0) }) { return }
        super.keyDown(with: event)
    }

    private func focusColumn(_ index: Int) {
        // Next turn, once SwiftUI has added the pane.
        DispatchQueue.main.async { [weak self] in
            guard let window = self?.window, let root = window.contentView,
                  let pane = Self.find(index, in: root) else { return }
            window.makeFirstResponder(pane)
        }
    }

    private static func find(_ index: Int, in view: NSView) -> FileOutlineView? {
        if let pane = view as? FileOutlineView, pane.column?.index == index { return pane }
        for child in view.subviews { if let found = find(index, in: child) { return found } }
        return nil
    }

    @objc func copy(_ sender: Any?) { model?.copySelection() }
    @objc func paste(_ sender: Any?) { model?.paste() }
}
