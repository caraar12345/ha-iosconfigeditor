import SwiftUI

/// Adds or edits a server profile.
struct ServerFormView: View {
    @Environment(ServerStore.self) private var servers
    @Environment(IdentityStore.self) private var identities
    @Environment(\.dismiss) private var dismiss

    @State private var server: ServerProfile
    @State private var password = ""
    @State private var showingKeys = false
    @State private var errorMessage: String?
    private let isNew: Bool

    init(server: ServerProfile?) {
        _server = State(initialValue: server ?? ServerProfile())
        isNew = server == nil
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Server") {
                    TextField("Name", text: $server.name)
                    TextField("Host", text: $server.host)
                        .textContentType(.URL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("Port", value: $server.port, format: .number.grouping(.never))
                        .keyboardType(.numberPad)
                    TextField("Username", text: $server.username)
                        .textContentType(.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("Start Folder", text: $server.startPath)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }

                Section {
                    Picker("Sign In With", selection: $server.authentication) {
                        Text("Password").tag(ServerProfile.Authentication.password)
                        ForEach(identities.identities) { identity in
                            Label(identity.name, systemImage: identity.kind == .secureEnclave ? "lock.shield" : "key")
                                .tag(ServerProfile.Authentication.identity(identity.id))
                        }
                    }
                    if server.authentication == .password {
                        SecureField("Password", text: $password)
                            .textContentType(.password)
                    }
                    Button("Manage SSH Keys…") { showingKeys = true }
                } header: {
                    Text("Authentication")
                } footer: {
                    Text("Add a key's public key to the SSH add-on's authorized_keys option before using it.")
                }

                if let trustedHostKey = server.trustedHostKey {
                    Section {
                        LabeledContent("Host Key", value: trustedHostKey)
                            .font(.footnote.monospaced())
                        Button("Forget Host Key", role: .destructive) { server.trustedHostKey = nil }
                    } footer: {
                        Text("Forget the host key if the server was reinstalled. You'll be asked to trust the new one on the next connection.")
                    }
                }

                if !isNew {
                    Section {
                        Button("Delete Server", role: .destructive) {
                            do {
                                try servers.delete(server)
                                dismiss()
                            } catch {
                                errorMessage = RemoteSession.describe(error)
                            }
                        }
                    }
                }
            }
            .navigationTitle(isNew ? "New Server" : "Edit Server")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", role: .confirm) { save() }
                        .disabled(server.host.isEmpty || server.username.isEmpty)
                }
            }
            .sheet(isPresented: $showingKeys) {
                NavigationStack { KeysView() }
            }
            .alert("Couldn't Save Server", isPresented: .constant(errorMessage != nil), presenting: errorMessage) { _ in
                Button("OK") { errorMessage = nil }
            } message: { message in
                Text(message)
            }
            .onAppear {
                password = (try? Keychain.string(for: server.passwordAccount)) ?? ""
            }
        }
    }

    /// Stores the password first: if that fails the profile isn't saved and the form stays open for a retry.
    private func save() {
        if server.startPath.isEmpty { server.startPath = "/" }
        do {
            if server.authentication == .password {
                try Keychain.set(password, for: server.passwordAccount)
            }
            try servers.upsert(server)
            if server.authentication != .password {
                Keychain.delete(server.passwordAccount)
            }
            dismiss()
        } catch {
            errorMessage = RemoteSession.describe(error)
        }
    }
}
