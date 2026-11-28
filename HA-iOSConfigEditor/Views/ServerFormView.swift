import SwiftUI

/// Adds or edits a server profile.
struct ServerFormView: View {
    @Environment(ServerStore.self) private var servers
    @Environment(IdentityStore.self) private var identities
    @Environment(\.dismiss) private var dismiss

    @State private var server: ServerProfile
    @State private var password = ""
    /// The password as stored when the form opened, or `.failure` if it couldn't be read.
    @State private var storedPassword: Result<String?, Error> = .success(nil)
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
            .alert("Server Settings", isPresented: .constant(errorMessage != nil), presenting: errorMessage) { _ in
                Button("OK") { errorMessage = nil }
            } message: { message in
                Text(message)
            }
            .onAppear {
                storedPassword = Result { try Keychain.string(for: server.passwordAccount) }
                switch storedPassword {
                case .success(let stored):
                    password = stored ?? ""
                case .failure(let error):
                    // Don't show an empty field as if it were the real password; saving it would erase it.
                    errorMessage = "Couldn't read the saved password, so it will be kept unless you type a new one. \(RemoteSession.describe(error))"
                }
            }
        }
    }

    /// Whether the password field holds something new to store. If the saved password couldn't be read, only a
    /// non-empty entry counts, so an unreadable password is never overwritten with an empty one.
    private var passwordChanged: Bool {
        switch storedPassword {
        case .success(let stored): password != (stored ?? "")
        case .failure: !password.isEmpty
        }
    }

    /// Stores a changed password, then the profile. If the profile can't be saved, the previous password is put
    /// back so the Keychain and the profile stay consistent; the form stays open for a retry.
    private func save() {
        if server.startPath.isEmpty { server.startPath = "/" }
        let account = server.passwordAccount
        let writesPassword = server.authentication == .password && passwordChanged
        do {
            if writesPassword {
                try Keychain.set(password, for: account)
            }
            do {
                try servers.upsert(server)
            } catch {
                if writesPassword, case .success(let previous) = storedPassword {
                    if let previous {
                        try? Keychain.set(previous, for: account)
                    } else {
                        Keychain.delete(account)
                    }
                }
                throw error
            }
            if server.authentication != .password {
                Keychain.delete(account)
            }
            dismiss()
        } catch {
            errorMessage = RemoteSession.describe(error)
        }
    }
}
