import SwiftUI

/// Lists SSH keys and creates new ones: Secure Enclave, generated Ed25519, or pasted.
struct KeysView: View {
    @Environment(IdentityStore.self) private var identities
    @Environment(ServerStore.self) private var servers
    @Environment(\.dismiss) private var dismiss

    private enum NewKey: Identifiable {
        case secureEnclave, ed25519, paste
        var id: Self { self }
    }

    @State private var newKey: NewKey?
    @State private var errorMessage: String?

    var body: some View {
        List {
            if identities.identities.isEmpty {
                ContentUnavailableView(
                    "No SSH Keys",
                    systemImage: "key",
                    description: Text("Create a key in the Secure Enclave, or paste an existing private key.")
                )
            }
            ForEach(identities.identities) { identity in
                NavigationLink(value: identity) {
                    Label {
                        VStack(alignment: .leading) {
                            Text(identity.name)
                            Text(identity.kind == .secureEnclave ? "Secure Enclave · ECDSA P-256" : keyType(identity))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: identity.kind == .secureEnclave ? "lock.shield" : "key")
                    }
                }
            }
            .onDelete { offsets in
                let doomed = offsets.map { identities.identities[$0] }
                // Refuse to delete a key a server still signs in with; that server could no longer connect.
                let inUse = doomed.compactMap { identity -> String? in
                    let users = servers.servers.filter { $0.authentication == .identity(identity.id) }.map(\.name)
                    guard !users.isEmpty else { return nil }
                    return "“\(identity.name)” is used by \(users.formatted(.list(type: .and)))."
                }
                guard inUse.isEmpty else {
                    errorMessage = inUse.joined(separator: "\n")
                        + "\n\nEdit those servers to use another key or a password first."
                    return
                }
                do {
                    for identity in doomed { try identities.delete(identity) }
                } catch {
                    errorMessage = RemoteSession.describe(error)
                }
            }
        }
        .navigationTitle("SSH Keys")
        .navigationDestination(for: SSHIdentity.self) { identity in
            KeyDetailView(identity: identity)
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Done", role: .close) { dismiss() }
            }
            ToolbarItem(placement: .primaryAction) {
                Menu("Add Key", systemImage: "plus") {
                    Button("Create in Secure Enclave", systemImage: "lock.shield") { newKey = .secureEnclave }
                        .disabled(!IdentityStore.isSecureEnclaveAvailable)
                    Button("Generate Ed25519 Key", systemImage: "key") { newKey = .ed25519 }
                    Button("Paste Private Key", systemImage: "doc.on.clipboard") { newKey = .paste }
                }
            }
        }
        .sheet(item: $newKey) { kind in
            NavigationStack { NewKeyForm(kind: kind) }
        }
        .alert("Couldn't Delete Key", isPresented: .constant(errorMessage != nil), presenting: errorMessage) { _ in
            Button("OK") { errorMessage = nil }
        } message: { message in
            Text(message)
        }
    }

    private func keyType(_ identity: SSHIdentity) -> String {
        identity.publicKey.split(separator: " ").first.map(String.init) ?? "Private key"
    }

    private struct NewKeyForm: View {
        let kind: NewKey

        @Environment(IdentityStore.self) private var identities
        @Environment(\.dismiss) private var dismiss
        @State private var name = ""
        @State private var privateKey = ""
        @State private var passphrase = ""
        @State private var error: String?

        var body: some View {
            Form {
                Section {
                    TextField("Name", text: $name, prompt: Text(defaultName))
                } footer: {
                    switch kind {
                    case .secureEnclave:
                        Text("The private key is created inside this device's Secure Enclave and can never be exported. Connecting asks for Face ID, Touch ID or your passcode.")
                    case .ed25519:
                        Text("The private key is stored in this device's Keychain.")
                    case .paste:
                        EmptyView()
                    }
                }
                if kind == .paste {
                    Section {
                        TextEditor(text: $privateKey)
                            .font(.caption.monospaced())
                            .frame(minHeight: 180)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        SecureField("Passphrase (if encrypted)", text: $passphrase)
                    } header: {
                        Text("Private Key")
                    } footer: {
                        Text("Paste the whole key, including the -----BEGIN … PRIVATE KEY----- line. OpenSSH, PEM and PKCS#8 formats work, with Ed25519, ECDSA or RSA keys. From 1Password, open the SSH key item and copy the private key.")
                    }
                }
                if let error {
                    Section { Text(error).foregroundStyle(.red) }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create", role: .confirm) { create() }
                        .disabled(kind == .paste && privateKey.isEmpty)
                }
            }
        }

        private var title: String {
            switch kind {
            case .secureEnclave: "Secure Enclave Key"
            case .ed25519: "New Ed25519 Key"
            case .paste: "Paste Private Key"
            }
        }

        private var defaultName: String {
            switch kind {
            case .secureEnclave: "\(UIDevice.current.name) Secure Enclave"
            case .ed25519: "\(UIDevice.current.name) Ed25519"
            case .paste: "Imported Key"
            }
        }

        private func create() {
            let name = name.isEmpty ? defaultName : name
            do {
                switch kind {
                case .secureEnclave: try identities.generateSecureEnclaveKey(name: name)
                case .ed25519: try identities.generateEd25519Key(name: name)
                case .paste: try identities.importPrivateKey(name: name, pem: privateKey, passphrase: passphrase)
                }
                dismiss()
            } catch {
                self.error = RemoteSession.describe(error)
            }
        }
    }
}

/// Shows a key's public half so it can be added to the SSH add-on's `authorized_keys`.
private struct KeyDetailView: View {
    let identity: SSHIdentity

    var body: some View {
        Form {
            Section {
                Text(identity.publicKey)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                Button("Copy Public Key", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = identity.publicKey
                }
                ShareLink(item: identity.publicKey)
            } header: {
                Text("Public Key")
            } footer: {
                Text("In Home Assistant, open Settings › Add-ons › Advanced SSH & Web Terminal › Configuration and add this line to authorized_keys.")
            }
            Section {
                LabeledContent("Type", value: identity.kind == .secureEnclave ? "Secure Enclave (ECDSA P-256)" : "Keychain")
                LabeledContent("Created", value: identity.createdAt.formatted(date: .abbreviated, time: .shortened))
            }
        }
        .navigationTitle(identity.name)
    }
}
