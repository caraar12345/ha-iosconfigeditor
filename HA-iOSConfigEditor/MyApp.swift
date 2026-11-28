import SwiftUI

@main struct MyApp: App {
    @State private var servers = ServerStore()
    @State private var identities = IdentityStore()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(servers)
                .environment(identities)
        }
    }
}
