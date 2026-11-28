import SwiftUI

/// Connects to a server and, once connected, shows its start folder. Owns the connection for everything pushed
/// beneath it; the connection closes when this view leaves the navigation stack.
struct ServerSessionView: View {
    @State private var session: RemoteSession

    init(server: ServerProfile, servers: ServerStore, identities: IdentityStore) {
        _session = State(initialValue: RemoteSession(server: server, servers: servers, identities: identities))
    }

    var body: some View {
        Group {
            switch session.state {
            case .idle, .connecting:
                ProgressView("Connecting to \(session.server.host)…")
            case .connected:
                DirectoryView(path: session.server.startPath, session: session)
            case .awaitingTrust(let fingerprint):
                trustPrompt(fingerprint: fingerprint)
            case .failed(let message):
                ContentUnavailableView {
                    Label("Couldn't Connect", systemImage: "network.slash")
                } description: {
                    Text(message)
                } actions: {
                    Button("Try Again") { Task { await session.connect() } }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        .navigationTitle(session.server.name)
        .navigationDestination(for: RemoteItem.self) { item in
            if item.isDirectory {
                DirectoryView(path: item.path, session: session)
            } else {
                FileEditorView(item: item, session: session)
            }
        }
        .task {
            if case .idle = session.state { await session.connect() }
        }
    }

    private func trustPrompt(fingerprint: String) -> some View {
        ContentUnavailableView {
            Label("Trust This Server?", systemImage: "lock.shield")
        } description: {
            VStack(spacing: 12) {
                Text("This is the first connection to \(session.server.host). Check that the host key fingerprint matches the server before trusting it.")
                Text(fingerprint)
                    .font(.footnote.monospaced())
                    .textSelection(.enabled)
                    .padding(8)
                    .background(.quaternary, in: .rect(cornerRadius: 8))
                Text("On the server, `ssh-keygen -lf /etc/ssh/ssh_host_<type>_key.pub` prints each host key's fingerprint.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } actions: {
            Button("Trust and Connect") { Task { await session.trustHostKey(fingerprint) } }
                .buttonStyle(.borderedProminent)
        }
    }
}
