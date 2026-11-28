import Runestone
import SwiftUI

/// Opens a remote text file in Runestone and saves it back over SFTP.
struct FileEditorView: View {
    let item: RemoteItem
    let session: RemoteSession

    private enum Phase {
        case loading
        case loaded(EditorDocument)
        case failed(String)
    }

    @State private var phase = Phase.loading
    @State private var stamp: RemoteFileStamp?
    @State private var controller = EditorController()
    @State private var isDirty = false
    @State private var isSaving = false
    @State private var lineWrapping = true
    @State private var saveError: String?
    @State private var showingConflict = false
    @State private var confirmingDiscard = false
    @State private var loadID = UUID()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        content
            .navigationTitle(item.name)
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarBackButtonHidden(isDirty)
            .toolbar { toolbar }
            .task(id: loadID) { await load() }
            .alert("Couldn't Save", isPresented: .constant(saveError != nil), presenting: saveError) { _ in
                Button("OK") { saveError = nil }
            } message: { message in
                Text(message)
            }
            .alert("File Changed on Server", isPresented: $showingConflict) {
                Button("Overwrite", role: .destructive) { Task { await save(force: true) } }
                Button("Discard My Changes and Reload", role: .destructive) { reload() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("\(item.name) was modified since you opened it, perhaps from the Home Assistant UI or another editor.")
            }
            .confirmationDialog("Discard unsaved changes?", isPresented: $confirmingDiscard, titleVisibility: .visible) {
                Button("Save and Close") {
                    Task {
                        // Stay open if anything was typed while the save was in flight.
                        if await save(force: false), !isDirty { dismiss() }
                    }
                }
                Button("Discard Changes", role: .destructive) { dismiss() }
            }
    }

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .loading:
            ProgressView("Opening \(item.name)…")
        case .failed(let message):
            ContentUnavailableView {
                Label("Couldn't Open File", systemImage: "doc.questionmark")
            } description: {
                Text(message)
            } actions: {
                Button("Try Again") { reload() }
            }
        case .loaded(let document):
            RunestoneEditor(
                state: document.state,
                controller: controller,
                lineWrapping: lineWrapping,
                onChange: { if !isDirty { isDirty = true } }
            )
            .id(loadID)
            .ignoresSafeArea(.container, edges: .bottom)
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if isDirty {
            ToolbarItem(placement: .topBarLeading) {
                Button("Back", systemImage: "chevron.backward") { confirmingDiscard = true }
            }
        }
        ToolbarItem(placement: .primaryAction) {
            if isSaving {
                ProgressView()
            } else {
                Button("Save", systemImage: "square.and.arrow.down") {
                    Task { await save(force: false) }
                }
                .keyboardShortcut("s", modifiers: .command)
                .disabled(!isDirty)
            }
        }
        ToolbarItem(placement: .secondaryAction) {
            Toggle("Wrap Lines", systemImage: "text.word.spacing", isOn: $lineWrapping)
        }
        if case .loaded(let document) = phase {
            ToolbarItem(placement: .secondaryAction) {
                Text(document.language?.name ?? "Plain Text")
            }
        }
    }

    private func load() async {
        phase = .loading
        isDirty = false
        do {
            let (text, stamp) = try await session.withReconnect { try await $0.readTextFile(item.path) }
            self.stamp = stamp
            phase = .loaded(await EditorDocument.prepare(text: text, fileName: item.name))
        } catch {
            phase = .failed(RemoteSession.describe(error))
        }
    }

    private func reload() {
        loadID = UUID()
    }

    /// - Returns: `true` if the file was saved.
    @discardableResult
    private func save(force: Bool) async -> Bool {
        guard case .loaded = phase else { return false }
        isSaving = true
        defer { isSaving = false }

        let text = controller.text
        let expected = force ? nil : stamp
        do {
            stamp = try await session.withReconnect { connection in
                try await connection.writeTextFile(item.path, text: text, expected: expected)
            } retry: { connection in
                // The connection may have dropped after the first attempt's rename but before its reply; then the
                // file already holds this text and retrying with the old stamp would report a false conflict.
                if let landed = try? await connection.readTextFile(item.path), landed.text == text {
                    return landed.stamp
                }
                return try await connection.writeTextFile(item.path, text: text, expected: expected)
            }
            // Only clear the flag if nothing was typed while the save was in flight.
            if controller.text == text { isDirty = false }
            return true
        } catch SFTPConnectionError.modifiedOnServer {
            showingConflict = true
        } catch {
            saveError = RemoteSession.describe(error)
        }
        return false
    }
}
