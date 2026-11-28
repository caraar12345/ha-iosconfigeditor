import Foundation
import SwiftSFTP

/// An entry in a remote directory listing.
nonisolated struct RemoteItem: Identifiable, Hashable, Sendable {
    var name: String
    var path: String
    var isDirectory: Bool
    var isSymlink: Bool
    var size: UInt64
    var modified: Date?

    var id: String { path }
}

/// What the file looked like when it was opened, so a save can detect edits made elsewhere (e.g. by the HA UI).
nonisolated struct RemoteFileStamp: Equatable, Sendable {
    var size: UInt64
    var modificationTime: UInt
}

nonisolated enum SFTPConnectionError: LocalizedError {
    /// First connection to this server: the user must confirm the host key fingerprint.
    case untrustedHostKey(fingerprint: String)
    /// The server's host key changed since it was trusted.
    case hostKeyMismatch(expected: String, actual: String)
    case notConnected
    case fileTooLarge(UInt64)
    case notText
    case modifiedOnServer

    var errorDescription: String? {
        switch self {
        case .untrustedHostKey(let fingerprint):
            "The server's host key isn't trusted yet (\(fingerprint))."
        case .hostKeyMismatch(let expected, let actual):
            "The server's host key has changed. Expected \(expected), got \(actual). This could mean someone is intercepting the connection, or the SSH add-on was reinstalled. If you're sure, edit the server and reset its host key."
        case .notConnected:
            "Not connected."
        case .fileTooLarge(let size):
            "The file is too large to edit (\(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)))."
        case .notText:
            "This file isn't UTF-8 text."
        case .modifiedOnServer:
            "The file changed on the server since you opened it."
        }
    }
}

/// A single SSH + SFTP session built on SwiftSFTP's libssh2 layer (Layer 0).
///
/// SwiftSFTP's high-level `SFTPClient` only supports passwords and private key files, so this goes one level down to
/// use `UserAuthPublicKey(session:username:publicKeyData:signHandler:)`, which lets a Secure Enclave key sign the
/// authentication request without its private key ever leaving the hardware.
///
/// libssh2 calls are blocking and the session isn't thread-safe, so every call runs on one private serial queue.
nonisolated final class SFTPConnection: @unchecked Sendable {
    private static let maximumEditableSize: UInt64 = 8 * 1024 * 1024
    private static let libraryInitialised: Void = { try? SSHInit() }()

    private let queue = DispatchQueue(label: "HA-iOSConfigEditor.SFTPConnection")
    private var session: LibSSH2Session?
    private var socket: SwiftSFTPSocket?
    private var sftp: LibSSH2SFTP?

    deinit {
        tearDown()
    }

    // MARK: - Connection

    /// Connects, verifies the host key and authenticates.
    ///
    /// - Parameter trustedFingerprint: Previously trusted `SHA256:` fingerprint, or `nil` on first connect (which
    ///   throws ``SFTPConnectionError/untrustedHostKey(fingerprint:)`` so the user can confirm it).
    func connect(
        host: String,
        port: Int,
        username: String,
        credential: SSHCredential,
        trustedFingerprint: String?
    ) async throws {
        try await run { [self] in
            _ = Self.libraryInitialised
            tearDown()

            let session = try SessionInit()
            self.session = session
            SessionSetBlocking(session: session, blocking: true)
            SessionSetTimeout(session: session, timeOut: 20)

            do {
                socket = try SessionHandshakeTCP(session: session, host: host, port: port)

                let fingerprint = try Self.fingerprint(session: session)
                guard let trustedFingerprint else {
                    throw SFTPConnectionError.untrustedHostKey(fingerprint: fingerprint)
                }
                guard trustedFingerprint == fingerprint else {
                    throw SFTPConnectionError.hostKeyMismatch(expected: trustedFingerprint, actual: fingerprint)
                }

                try Self.authenticate(session: session, username: username, credential: credential)
                sftp = try SFTPInit(session: session)
            } catch {
                tearDown()
                throw error
            }
        }
    }

    func disconnect() async {
        try? await run { [self] in tearDown() }
    }

    // MARK: - Files

    /// Lists a directory, folders first, then by name. Symlinks are resolved so linked folders can be browsed.
    func listDirectory(_ path: String) async throws -> [RemoteItem] {
        try await run { [self] in
            let sftp = try requireSFTP()
            let handle = try SFTPOpen(sftp: sftp, filename: path, flags: [], mode: .serverDefault, openType: .directory)
            defer { try? SFTPCloseHandle(handle: handle) }

            var items: [RemoteItem] = []
            while true {
                let entry = try SFTPReadDir(handle: handle, maximumNameLength: 4096)
                if entry.name.isEmpty { break }
                if entry.name == "." || entry.name == ".." { continue }

                let itemPath = Self.join(path, entry.name)
                var attributes = entry.attributes
                let isSymlink = Self.fileType(attributes) == .symbolicLink
                if isSymlink, let target = try? SFTPStat(sftp: sftp, path: itemPath, statType: .stat) {
                    attributes = target
                }
                items.append(RemoteItem(
                    name: entry.name,
                    path: itemPath,
                    isDirectory: Self.fileType(attributes) == .directory,
                    isSymlink: isSymlink,
                    size: attributes.fileSize,
                    modified: attributes.modificationTime > 0
                        ? Date(timeIntervalSince1970: TimeInterval(attributes.modificationTime))
                        : nil
                ))
            }

            return items.sorted {
                if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
        }
    }

    /// Reads a UTF-8 text file and returns its contents with a stamp for later conflict detection.
    func readTextFile(_ path: String) async throws -> (text: String, stamp: RemoteFileStamp) {
        try await run { [self] in
            let sftp = try requireSFTP()
            let handle = try SFTPOpen(sftp: sftp, filename: path, flags: .read, mode: .serverDefault, openType: .file)
            defer { try? SFTPCloseHandle(handle: handle) }

            let attributes = try SFTPFStat(handle: handle)
            guard attributes.fileSize <= Self.maximumEditableSize else {
                throw SFTPConnectionError.fileTooLarge(attributes.fileSize)
            }

            var data = Data()
            while true {
                let chunk = try SFTPRead(handle: handle, maximumLength: 64 * 1024)
                if chunk.isEmpty { break }
                data.append(chunk)
                guard UInt64(data.count) <= Self.maximumEditableSize else {
                    throw SFTPConnectionError.fileTooLarge(UInt64(data.count))
                }
            }

            guard let text = String(data: data, encoding: .utf8) else { throw SFTPConnectionError.notText }
            return (text, RemoteFileStamp(size: attributes.fileSize, modificationTime: attributes.modificationTime))
        }
    }

    /// Saves `text` to `path`.
    ///
    /// Regular files are written to a temporary sibling and renamed over the original, so a dropped connection can't
    /// leave Home Assistant with a half-written `configuration.yaml`. The original's permissions are kept.
    /// Symlinks are written in place so the link itself survives.
    ///
    /// - Parameter expected: The stamp from when the file was opened. If the file has changed since, throws
    ///   ``SFTPConnectionError/modifiedOnServer``. Pass `nil` to overwrite regardless.
    @discardableResult
    func writeTextFile(_ path: String, text: String, expected: RemoteFileStamp?) async throws -> RemoteFileStamp {
        try await run { [self] in
            let sftp = try requireSFTP()
            let data = Data(text.utf8)

            let current = try SFTPStat(sftp: sftp, path: path, statType: .stat)
            if let expected,
               expected != RemoteFileStamp(size: current.fileSize, modificationTime: current.modificationTime) {
                throw SFTPConnectionError.modifiedOnServer
            }

            let linkAttributes = try SFTPStat(sftp: sftp, path: path, statType: .linkStat)
            if Self.fileType(linkAttributes) == .symbolicLink {
                return try Self.write(data, to: path, sftp: sftp, flags: [.write, .truncate], mode: .serverDefault)
            } else {
                let mode = LibSSH2SFTPPOSIXPermissions(rawValue: current.permissions.rawValue & 0o7777)
                let directory = (path as NSString).deletingLastPathComponent
                let name = (path as NSString).lastPathComponent
                let temporaryPath = Self.join(directory, ".\(name).haedit-\(UUID().uuidString.prefix(8))")

                do {
                    // Rename keeps the inode, so this stamp still describes the file at `path` afterwards.
                    let stamp = try Self.write(data, to: temporaryPath, sftp: sftp, flags: [.write, .create, .exclusive], mode: mode)
                    try Self.replace(path, with: temporaryPath, sftp: sftp)
                    return stamp
                } catch {
                    try? SFTPUnlink(sftp: sftp, filename: temporaryPath)
                    throw error
                }
            }
        }
    }

    // MARK: - Private

    private func run<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(with: Result { try work() })
            }
        }
    }

    private func requireSFTP() throws -> LibSSH2SFTP {
        guard let sftp else { throw SFTPConnectionError.notConnected }
        return sftp
    }

    /// Releases libssh2 resources. Must run on `queue` (or from `deinit`, when nothing else can be using them).
    private func tearDown() {
        if let sftp { try? SFTPShutdown(sftp: sftp) }
        if let session {
            try? SessionDisconnect(session: session, description: "Bye")
            try? SessionFree(session: session)
        }
        if let socket { try? CloseSocket(socket) }
        sftp = nil
        session = nil
        socket = nil
    }

    private static func authenticate(session: LibSSH2Session, username: String, credential: SSHCredential) throws {
        switch credential {
        case .password(let password):
            try UserAuthPassword(session: session, username: username, password: password)
        case .privateKey(let pem, let passphrase):
            try UserAuthPublicKeyFromMemory(
                session: session,
                username: username,
                publicKeyFileData: "",
                privateKeyFileData: pem,
                passphrase: passphrase
            )
        case .externalSigner(let publicKeyBlob, let sign):
            try UserAuthPublicKey(session: session, username: username, publicKeyData: publicKeyBlob) { _, data in
                try sign(data)
            }
        }
    }

    /// OpenSSH-style fingerprint, e.g. `SHA256:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU`.
    private static func fingerprint(session: LibSSH2Session) throws -> String {
        guard let hash = HostKeyHash(session: session, hashType: .sha256) else {
            throw LibSSH2Error.nullPointer(function: "HostKeyHash")
        }
        let base64 = hash.base64EncodedString().trimmingCharacters(in: CharacterSet(charactersIn: "="))
        return "SHA256:\(base64)"
    }

    /// Writes `data` and returns the stamp of exactly what was written, read from the open handle so a
    /// concurrent writer replacing `path` afterwards can't be mistaken for this save.
    private static func write(
        _ data: Data,
        to path: String,
        sftp: LibSSH2SFTP,
        flags: LibSSH2SFTPFileOpenFlags,
        mode: LibSSH2SFTPPOSIXPermissions
    ) throws -> RemoteFileStamp {
        let handle = try SFTPOpen(sftp: sftp, filename: path, flags: flags, mode: mode, openType: .file)
        defer { try? SFTPCloseHandle(handle: handle) }

        var offset = 0
        while offset < data.count {
            let written = try SFTPWrite(handle: handle, data: data[offset ..< min(offset + 32 * 1024, data.count)])
            offset += written
        }
        // Not every server supports the fsync extension; the rename below is what makes the save safe.
        try? SFTPFSync(handle: handle)

        let written = try SFTPFStat(handle: handle)
        return RemoteFileStamp(size: written.fileSize, modificationTime: written.modificationTime)
    }

    /// Atomically replaces `path` with `temporaryPath`, preferring OpenSSH's posix-rename extension.
    private static func replace(_ path: String, with temporaryPath: String, sftp: LibSSH2SFTP) throws {
        do {
            try SFTPPOSIXRename(sftp: sftp, sourceFilename: temporaryPath, destinationFilename: path)
        } catch {
            try SFTPRename(
                sftp: sftp,
                sourceFilename: temporaryPath,
                destinationFilename: path,
                flags: [.overwrite, .atomic, .native]
            )
        }
    }

    private static func fileType(_ attributes: LibSSH2SFTPAttributes) -> LibSSH2SFTPPOSIXPermissions {
        LibSSH2SFTPPOSIXPermissions(rawValue: attributes.permissions.rawValue & LibSSH2SFTPPOSIXPermissions.fileTypeMask.rawValue)
    }

    static func join(_ directory: String, _ name: String) -> String {
        directory.hasSuffix("/") ? directory + name : directory + "/" + name
    }
}
