import SwiftUI

/// Lists one remote directory. Folders push another `DirectoryView`; files open in the editor.
struct DirectoryView: View {
    let path: String
    let session: RemoteSession

    @State private var items: [RemoteItem]?
    @State private var error: String?
    /// A refresh that failed while an earlier listing is still on screen.
    @State private var refreshError: String?
    @State private var showHidden = false
    @State private var searchText = ""

    var body: some View {
        Group {
            if let items {
                List(filtered(items)) { item in
                    NavigationLink(value: item) {
                        row(for: item)
                    }
                }
                .overlay {
                    if filtered(items).isEmpty {
                        ContentUnavailableView.search(text: searchText)
                    }
                }
                .searchable(text: $searchText, prompt: "Filter")
            } else if let error {
                ContentUnavailableView {
                    Label("Couldn't List Folder", systemImage: "folder.badge.questionmark")
                } description: {
                    Text(error)
                } actions: {
                    Button("Try Again") { Task { await load() } }
                }
            } else {
                ProgressView()
            }
        }
        .navigationTitle(path == "/" ? "/" : (path as NSString).lastPathComponent)
        .toolbar {
            ToolbarItem(placement: .secondaryAction) {
                Toggle("Show Hidden Files", systemImage: "eye", isOn: $showHidden)
            }
        }
        .refreshable { await load() }
        .task { await load() }
        .alert("Couldn't Refresh Folder", isPresented: .constant(refreshError != nil), presenting: refreshError) { _ in
            Button("Try Again") {
                refreshError = nil
                Task { await load() }
            }
            Button("OK", role: .cancel) { refreshError = nil }
        } message: { message in
            Text("\(message)\n\nThe list shown may be out of date.")
        }
    }

    private func filtered(_ items: [RemoteItem]) -> [RemoteItem] {
        items.filter { item in
            (showHidden || !item.name.hasPrefix("."))
                && (searchText.isEmpty || item.name.localizedStandardContains(searchText))
        }
    }

    private func row(for item: RemoteItem) -> some View {
        Label {
            VStack(alignment: .leading) {
                Text(item.name)
                if !item.isDirectory {
                    HStack {
                        Text(ByteCountFormatter.string(fromByteCount: Int64(item.size), countStyle: .file))
                        if let modified = item.modified {
                            Text(modified, format: .relative(presentation: .named))
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
        } icon: {
            Image(systemName: icon(for: item))
                .foregroundStyle(item.isDirectory ? Color.accentColor : .secondary)
        }
    }

    private func icon(for item: RemoteItem) -> String {
        if item.isDirectory { return item.isSymlink ? "folder.badge.gearshape" : "folder" }
        switch (item.name as NSString).pathExtension.lowercased() {
        case "yaml", "yml", "json", "toml", "conf", "ini": return "doc.badge.gearshape"
        case "py", "js", "sh", "ts": return "chevron.left.forwardslash.chevron.right"
        case "md", "txt", "log": return "doc.text"
        default: return "doc"
        }
    }

    private func load() async {
        do {
            items = try await session.withReconnect { try await $0.listDirectory(path) }
            error = nil
        } catch {
            if items == nil {
                self.error = RemoteSession.describe(error)
            } else {
                refreshError = RemoteSession.describe(error)
            }
        }
    }
}
