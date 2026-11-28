import SwiftUI

/// Root screen: the list of Home Assistant servers.
struct ContentView: View {
    @Environment(ServerStore.self) private var servers
    @Environment(IdentityStore.self) private var identities

    @State private var editing: ServerProfile?
    @State private var addingServer = false
    @State private var showingKeys = false

    var body: some View {
        NavigationStack {
            List {
                ForEach(servers.servers) { server in
                    NavigationLink(value: server) {
                        VStack(alignment: .leading) {
                            Text(server.name)
                            Text("\(server.username)@\(server.host):\(server.port.formatted(.number.grouping(.never)))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .swipeActions {
                        Button("Edit", systemImage: "pencil") { editing = server }
                    }
                    .contextMenu {
                        Button("Edit", systemImage: "pencil") { editing = server }
                    }
                }
            }
            .overlay {
                if servers.servers.isEmpty {
                    ContentUnavailableView {
                        Label("No Servers", systemImage: "server.rack")
                    } description: {
                        Text("Add your Home Assistant host. It needs an SSH add-on with SFTP enabled, such as Advanced SSH & Web Terminal.")
                    } actions: {
                        Button("Add Server") { addingServer = true }
                            .buttonStyle(.borderedProminent)
                    }
                }
            }
            .navigationTitle("Servers")
            .navigationDestination(for: ServerProfile.self) { server in
                ServerSessionView(server: server, servers: servers, identities: identities)
            }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("Add Server", systemImage: "plus") { addingServer = true }
                }
                ToolbarItem(placement: .secondaryAction) {
                    Button("SSH Keys", systemImage: "key") { showingKeys = true }
                }
            }
            .sheet(isPresented: $addingServer) { ServerFormView(server: nil) }
            .sheet(item: $editing) { server in ServerFormView(server: server) }
            .sheet(isPresented: $showingKeys) {
                NavigationStack { KeysView() }
            }
        }
    }
}

#Preview {
    ContentView()
        .environment(ServerStore())
        .environment(IdentityStore())
}
