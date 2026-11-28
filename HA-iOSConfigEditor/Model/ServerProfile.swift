import Foundation
import Observation

/// A Home Assistant host reachable over SSH/SFTP (e.g. via the "Advanced SSH & Web Terminal" add-on).
struct ServerProfile: Codable, Identifiable, Hashable {
    enum Authentication: Codable, Hashable {
        /// Password is stored in the Keychain under ``ServerProfile/passwordAccount``.
        case password
        case identity(UUID)
    }

    var id = UUID()
    var name = "Home Assistant"
    var host = "homeassistant.local"
    var port = 22
    var username = "root"
    /// Where browsing starts. `/homeassistant` is the config folder in current HA OS add-ons (older ones use `/config`).
    var startPath = "/homeassistant"
    var authentication = Authentication.password
    /// `SHA256:` host key fingerprint trusted on first connect.
    var trustedHostKey: String?

    nonisolated var passwordAccount: String { "server.\(id.uuidString).password" }
}

/// Persists server profiles as JSON in Application Support. Passwords live in the Keychain.
@Observable
final class ServerStore {
    private(set) var servers: [ServerProfile] = []

    private let fileURL = URL.applicationSupportDirectory.appending(path: "servers.json")

    init() {
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode([ServerProfile].self, from: data) {
            servers = decoded
        }
    }

    func server(withID id: UUID) -> ServerProfile? {
        servers.first { $0.id == id }
    }

    func upsert(_ server: ServerProfile) {
        if let index = servers.firstIndex(where: { $0.id == server.id }) {
            servers[index] = server
        } else {
            servers.append(server)
        }
        save()
    }

    func delete(_ server: ServerProfile) {
        Keychain.delete(server.passwordAccount)
        servers.removeAll { $0.id == server.id }
        save()
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(servers).write(to: fileURL, options: .atomic)
        } catch {
            assertionFailure("Failed to save servers: \(error)")
        }
    }
}
