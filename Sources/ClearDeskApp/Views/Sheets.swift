import AppKit
import ClearDeskCore
import SwiftUI

struct BatchRenameSheet: View {
    private enum Style: String, CaseIterable {
        case replace = "Replace Text", add = "Add Text", format = "Number"
    }

    let services: AppServices
    let model: BrowserModel
    @Environment(\.dismiss) private var dismiss
    @State private var style = Style.replace
    @State private var find = ""
    @State private var text = ""
    @State private var addBefore = false
    @State private var start = 1

    private var plan: [BatchRenamer.Step] {
        let mode: BatchRenamer.Mode
        switch style {
        case .replace: mode = .replace(find: find, with: text)
        case .add: mode = .add(text: text, before: addBefore)
        case .format: mode = .format(base: text, startAt: start)
        }
        return BatchRenamer.plan(model.selectedItems, mode: mode)
    }

    var body: some View {
        let steps = plan
        VStack(alignment: .leading, spacing: 14) {
            Text("Rename \(steps.count) Items").font(.headline)
            Picker("Method", selection: $style) { ForEach(Style.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                .pickerStyle(.segmented)
                .labelsHidden()
            switch style {
            case .replace:
                TextField("Find", text: $find)
                TextField("Replace with", text: $text)
            case .add:
                TextField("Text", text: $text)
                Picker("Position", selection: $addBefore) {
                    Text("After name").tag(false)
                    Text("Before name").tag(true)
                }
            case .format:
                TextField("Name", text: $text)
                Stepper("Start at \(start)", value: $start, in: 0...99_999)
            }
            if let first = steps.first { Text("Example: \(first.newName)").foregroundStyle(.secondary).lineLimit(1) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Rename") {
                    if let batch = services.performNow({ try services.operations.rename(steps) }) {
                        model.selection = Set(batch.resultingURLs.map(\.path))
                    }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(style == .replace ? find.isEmpty : text.isEmpty)
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(20)
        .frame(width: 420)
    }
}

struct GoToFolderSheet: View {
    let model: BrowserModel
    @Environment(\.dismiss) private var dismiss
    @State private var path = ""
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Go to Folder").font(.headline)
            TextField("~/Documents or /usr/local", text: $path).textFieldStyle(.roundedBorder).onSubmit(go)
            if let problem { Text(problem).foregroundStyle(.red).font(.callout) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Go", action: go).keyboardShortcut(.defaultAction).disabled(path.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440)
    }

    private func go() {
        guard let url = PathTrail.resolve(path, relativeTo: model.folder, home: model.services.home), let item = FileItem.load(url) else {
            problem = "That folder can't be found."
            return
        }
        dismiss()
        if item.isDirectory {
            model.go(to: url)
        } else {
            model.go(to: url.deletingLastPathComponent())
            model.selection = [url.path]
        }
    }
}

struct ConnectSheet: View {
    private static let schemes: Set<String> = ["smb", "afp", "nfs", "ftp", "http", "https"]
    @Environment(\.dismiss) private var dismiss
    @State private var address = "smb://"

    private var url: URL? {
        guard let url = URL(string: address), let scheme = url.scheme?.lowercased(), Self.schemes.contains(scheme), url.host() != nil else { return nil }
        return url
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Connect to Server").font(.headline)
            TextField("smb://server/share", text: $address).textFieldStyle(.roundedBorder)
            Text("macOS handles the sign-in. The server then appears under Locations.").font(.callout).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Connect") {
                    if let url { NSWorkspace.shared.open(url) }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(url == nil)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}
