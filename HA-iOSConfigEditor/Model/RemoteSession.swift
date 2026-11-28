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
    private var reconnectTask: Task<Void, Error>?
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
    /// retries. SFTP-level failures (missing file, permission denied) and save conflicts are not retried.
    ///
    /// The reconnect is silent: it doesn't change ``state``, so screens already on the navigation stack stay put,
    /// and concurrent callers share one attempt (and so one Face ID prompt).
    ///
    /// - Parameter retry: What to run after reconnecting, if it differs from `work`. Writes use this to check
    ///   whether their first attempt already landed before the connection dropped.
    func withReconnect<T>(
        _ work: (SFTPConnection) async throws -> T,
        retry: ((SFTPConnection) async throws -> T)? = nil
    ) async throws -> T {
        do {
            return try await work(connection)
        } catch {
            guard Self.isConnectionLost(error) else { throw error }
            try await reconnectSilently()
            if let retry {
                return try await retry(connection)
            }
            return try await work(connection)
        }
    }

    private func reconnectSilently() async throws {
        if let reconnectTask {
            return try await reconnectTask.value
        }
        let server = server
        let credential = try makeCredential()
        let task = Task {
            try await connection.connect(
                host: server.host,
                port: server.port,
                username: server.username,
                credential: credential,
                trustedFingerprint: server.trustedHostKey
            )
        }
        reconnectTask = task
        defer { reconnectTask = nil }
        try await task.value
    }

    /// Transport failures only. SwiftSFTP reports SFTP status errors (missing file, permission denied) as
    /// `.sftp` or `.sftpProtocol`; those mean the connection is fine and a retry would fail the same way.
    private static func isConnectionLost(_ error: Error) -> Bool {
        switch error {
        case SFTPConnectionError.notConnected:
            return true
        case let error as LibSSH2Error:
            switch error {
            case .socketNone, .socketSend, .socketReceive, .socketDisconnect, .socketTimeout, .badSocket, .timeout,
                 .channelClosed, .channelEOFSent, .channelFailure, .channelUnknown, .bannerReceive,
                 .keyExchangeFailure, .decrypt, .invalidMAC:
                return true
            default:
                return false
            }
        default:
            return false
        }
    }

    private func makeCredential() throws -> SSHCredential {
        switch server.authentication {
        case .password:
            return .password(try Keychain.string(for: server.passwordAccount) ?? "")
        case .identity(let id):
            guard let identity = identities.identity(withID: id) else { throw SSHIdentityError.identityNotFound }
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
