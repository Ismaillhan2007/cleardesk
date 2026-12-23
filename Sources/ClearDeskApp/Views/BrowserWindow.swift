import AppKit
import ClearDeskCore
import SwiftUI

struct BrowserWindow: View {
    @Bindable private var services: AppServices
    @State private var model: BrowserModel
    @Environment(\.openWindow) private var openWindow

    init(services: AppServices, start: BrowserLocation) {
        self.services = services
        _model = State(wrappedValue: BrowserModel(services: services, start: start))
    }

    var body: some View {
        NavigationSplitView {
            SidebarView(services: services, model: model)
                .navigationSplitViewColumnWidth(min: 170, ideal: 210, max: 320)
        } detail: {
            detail
                .navigationTitle(model.title)
                .toolbar { BrowserToolbar(services: services, model: model) }
                .searchable(text: $model.searchText, placement: .toolbar, prompt: "Search")
                .inspector(isPresented: $services.preferences.showInspector) {
                    InspectorView(services: services, model: model)
                        .inspectorColumnWidth(min: 220, ideal: 270, max: 380)
                }
        }
        .focusedSceneValue(\.browser, model)
        .background(WindowReader { window in
            window.tabbingMode = .preferred
            guard let host = services.pendingTabHost, host !== window else { return }
            services.pendingTabHost = nil
            host.addTabbedWindow(window, ordered: .above)
            window.makeKeyAndOrderFront(nil)
        })
        .onAppear {
            services.openWindow = { openWindow(value: WindowSeed(location: $0)) }
            model.activate()
            if let first = services.launchRequests.first {
                model.go(to: first)
                services.launchRequests.dropFirst().forEach { services.openWindow?($0) }
                services.launchRequests = []
            }
        }
        .onChange(of: services.revision) { model.reload() }
        .onChange(of: services.preferences.showHiddenFiles) { model.reload() }
        .sheet(item: $model.sheet) { sheet in
            switch sheet {
            case .batchRename: BatchRenameSheet(services: services, model: model)
            case .goToFolder: GoToFolderSheet(model: model)
            case .connectToServer: ConnectSheet()
            }
        }
        .alert(
            "ClearDesk",
            isPresented: Binding(get: { services.errorMessage != nil }, set: { if !$0 { services.errorMessage = nil } }),
            actions: { Button("OK", role: .cancel) {} },
            message: { Text(services.errorMessage ?? "") }
        )
    }

    private var detail: some View {
        VStack(spacing: 0) {
            if model.isSearching { SearchScopeBar(model: model, isIndexing: services.isIndexing) }
            ZStack {
                files
                if model.visibleItems.isEmpty { emptyState }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .bottom) { ActivityOverlay(services: services) }
            if services.preferences.showPathBar, let folder = model.folder { PathBar(model: model, folder: folder) }
            if services.preferences.showStatusBar { StatusBar(services: services, model: model) }
        }
    }

    @ViewBuilder
    private var files: some View {
        switch model.effectiveMode {
        case .icons:
            IconGrid(
                model: model, groups: model.groups, selection: model.selection,
                iconSize: services.preferences.iconSize, renamingPath: model.renamingPath
            )
        case .list:
            FileList(model: model, groups: model.groups, selection: model.selection, sort: model.settings.sort, renamingPath: model.renamingPath)
        case .columns:
            ColumnsView(model: model)
        case .gallery:
            GalleryView(model: model)
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if let error = model.loadError {
            ContentUnavailableView {
                Label("Can't Open This Folder", systemImage: "lock")
            } description: {
                Text("\(error)\n\nIf macOS is blocking access, allow ClearDesk under Full Disk Access.")
            } actions: {
                Button("Open Full Disk Access Settings…") { SystemSettings.openFullDiskAccess() }
                Button("Try Again") { model.reload() }
            }
        } else if model.isSearching {
            if !model.isSearchRunning { ContentUnavailableView.search(text: model.searchText).allowsHitTesting(false) }
        } else if model.effectiveMode != .columns {
            Text(model.isTrash ? "Trash is empty" : "No items")
                .foregroundStyle(.tertiary)
                .allowsHitTesting(false)
        }
    }
}

/// Hands over the NSWindow once the view is in one.
struct WindowReader: NSViewRepresentable {
    let onWindow: (NSWindow) -> Void

    init(_ onWindow: @escaping (NSWindow) -> Void) { self.onWindow = onWindow }

    func makeNSView(context: Context) -> NSView {
        let view = Reader()
        view.onWindow = onWindow
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}

    private final class Reader: NSView {
        var onWindow: ((NSWindow) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, let onWindow else { return }
            self.onWindow = nil
            DispatchQueue.main.async { onWindow(window) }
        }
    }
}

private struct BrowserToolbar: ToolbarContent {
    let services: AppServices
    let model: BrowserModel

    private var showsSweep: Bool {
        guard services.desk.sweepableCount > 0 else { return false }
        switch model.location {
        case .deskOverview, .deskKind: return true
        case .folder(let url): return url.path == services.home.appendingPathComponent("Desktop").path
        default: return false
        }
    }

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button { model.goBack() } label: { Label("Back", systemImage: "chevron.left") }
                .disabled(!model.history.canGoBack)
            Button { model.goForward() } label: { Label("Forward", systemImage: "chevron.right") }
                .disabled(!model.history.canGoForward)
        }
        ToolbarItem {
            Picker("View", selection: Binding(get: { model.settings.mode }, set: { model.settings.mode = $0 })) {
                Label("Icons", systemImage: "square.grid.2x2").tag(ViewMode.icons)
                Label("List", systemImage: "list.bullet").tag(ViewMode.list)
                Label("Columns", systemImage: "rectangle.split.3x1").tag(ViewMode.columns)
                Label("Gallery", systemImage: "squares.below.rectangle").tag(ViewMode.gallery)
            }
            .pickerStyle(.segmented)
        }
        ToolbarItem {
            Menu {
                Picker("Sort By", selection: Binding(get: { model.settings.sort.key }, set: { model.sort(by: $0) })) {
                    ForEach(SortKey.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.inline)
                Picker("Group By", selection: Binding(get: { model.settings.group }, set: { model.settings.group = $0 })) {
                    ForEach(GroupKey.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.inline)
            } label: { Label("Sort and Group", systemImage: "arrow.up.arrow.down") }
        }
        ToolbarItem {
            Menu {
                Button("New Folder") { model.newFolder() }
                Divider()
                ForEach(FileTemplate.all) { template in Button(template.title) { model.newFile(template) } }
            } label: { Label("New", systemImage: "plus") }
                .disabled(model.isTrash)
        }
        ToolbarItem {
            ShareLink(items: model.selectedURLs) { Label("Share", systemImage: "square.and.arrow.up") }
                .disabled(model.selection.isEmpty)
        }
        ToolbarItem {
            Button { services.preferences.showInspector.toggle() } label: { Label("Info", systemImage: "info.circle") }
        }
        if showsSweep {
            ToolbarItem {
                Button("Sweep Desktop (\(services.desk.sweepableCount))") { services.desk.sweep() }
                    .buttonStyle(.borderedProminent)
            }
        }
        if model.isTrash {
            ToolbarItem { Button("Empty Trash") { services.emptyTrash() }.disabled(model.items.isEmpty) }
        }
    }
}

private struct SearchScopeBar: View {
    @Bindable var model: BrowserModel
    let isIndexing: Bool

    var body: some View {
        HStack(spacing: 10) {
            Text("Search:").foregroundStyle(.secondary)
            Picker("Search", selection: $model.searchWholeMac) {
                Text("This Mac").tag(true)
                Text(model.location.title).tag(false)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .disabled(model.folder == nil)
            if isIndexing { Text("Still reading your files; more results may appear.").foregroundStyle(.secondary) }
            Spacer()
            if model.isSearchRunning { ProgressView().controlSize(.small) }
        }
        .font(.callout)
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(.bar)
    }
}

private struct ActivityOverlay: View {
    let services: AppServices

    var body: some View {
        VStack(spacing: 8) {
            ForEach(services.transfers) { transfer in
                HStack(spacing: 12) {
                    if transfer.total > 1 {
                        ProgressView(value: Double(transfer.finished), total: Double(transfer.total)).frame(width: 120)
                    } else {
                        ProgressView().controlSize(.small)
                    }
                    Text(transfer.title).lineLimit(1).truncationMode(.middle)
                    if transfer.total > 1 { Button("Stop") { transfer.cancel.cancel() } }
                }
                .modifier(Capsuled())
            }
            if let toast = services.toast {
                HStack(spacing: 12) {
                    Text(toast)
                    if services.undoTitle != nil { Button("Undo") { services.undo() }.buttonStyle(.link) }
                }
                .modifier(Capsuled())
            }
        }
        .padding(.bottom, 16)
        .animation(.easeOut(duration: 0.2), value: services.transfers.count)
        .animation(.easeOut(duration: 0.2), value: services.toast)
    }

    private struct Capsuled: ViewModifier {
        func body(content: Content) -> some View {
            content
                .font(.callout)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(.regularMaterial, in: Capsule())
                .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}
