import Foundation
import Observation
import SwiftSFTP

/// Owns one live SFTP connection for a server and drives the connect / trust-host-key flow for the UI.
@Observable
final class RemoteSession {
    enum State {
        case idle
        case connecting
        case connected
        /// First connect: waiting for the user to confirm this fingerprint.
        case awaitingTrust(fingerprint: String)
        case failed(String)
    }

    private(set) var state = State.idle
    private(set) var server: ServerProfile

    let connection = SFTPConnection()
    private let servers: ServerStore
    private let identities: IdentityStore

    init(server: ServerProfile, servers: ServerStore, identities: IdentityStore) {
        self.server = server
        self.servers = servers
        self.identities = identities
    }

    var isConnected: Bool {
        if case .connected = state { true } else { false }
    }

    func connect() async {
        state = .connecting
        do {
            let credential = try makeCredential()
            try await connection.connect(
                host: server.host,
                port: server.port,
                username: server.username,
                credential: credential,
                trustedFingerprint: server.trustedHostKey
            )
            state = .connected
        } catch SFTPConnectionError.untrustedHostKey(let fingerprint) {
            state = .awaitingTrust(fingerprint: fingerprint)
        } catch {
            state = .failed(Self.describe(error))
        }
    }

    /// Records the fingerprint the user confirmed, then connects for real.
    func trustHostKey(_ fingerprint: String) async {
        var trusted = server
        trusted.trustedHostKey = fingerprint
        do {
            try servers.upsert(trusted)
        } catch {
            state = .failed("Couldn't save the trusted host key: \(Self.describe(error))")
            return
        }
        server = trusted
        await connect()
    }

    func disconnect() async {
        await connection.disconnect()
        state = .idle
    }

    /// Reconnects once if the session dropped (e.g. iOS closed the socket while the app was backgrounded), then
    /// retries `work`. SFTP-level failures (missing file, permission denied) and save conflicts are not retried.
    func withReconnect<T>(_ work: (SFTPConnection) async throws -> T) async throws -> T {
        do {
            return try await work(connection)
        } catch {
            guard Self.isConnectionLost(error) else { throw error }
            await connect()
            guard isConnected else { throw error }
            return try await work(connection)
        }
    }

    private static func isConnectionLost(_ error: Error) -> Bool {
        switch error {
        case SFTPConnectionError.notConnected:
            true
        case let error as LibSSH2Error:
            if case .sftp = error { false } else { true }
        default:
            false
        }
    }

    private func makeCredential() throws -> SSHCredential {
        switch server.authentication {
        case .password:
            return .password(try Keychain.string(for: server.passwordAccount) ?? "")
        case .identity(let id):
            guard let identity = identities.identity(withID: id) else { throw SSHIdentityError.missingSecret }
            return try identities.credential(for: identity)
        }
    }

    static func describe(_ error: Error) -> String {
        if let error = error as? LocalizedError, let description = error.errorDescription {
            return description
        }
        return String(describing: error)
    }
}
