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
            let handle = try open(path, flags: [], mode: .serverDefault, type: .directory)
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
            let handle = try open(path, flags: .read, mode: .serverDefault, type: .file)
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
    /// leave Home Assistant with a half-written `configuration.yaml`. Before the rename, the temporary file is given
    /// the original's permission bits (and owner/group where the server allows), because the mode sent at creation
    /// is reduced by the server's umask. Symlinks are written in place so the link itself survives.
    ///
    /// - Parameter expected: The stamp from when the file was opened. If the file has changed or disappeared since,
    ///   throws ``SFTPConnectionError/modifiedOnServer``. Pass `nil` to overwrite regardless; if the file was
    ///   deleted, it is created again.
    @discardableResult
    func writeTextFile(_ path: String, text: String, expected: RemoteFileStamp?) async throws -> RemoteFileStamp {
        try await run { [self] in
            let sftp = try requireSFTP()
            let data = Data(text.utf8)

            let current: LibSSH2SFTPAttributes?
            do {
                current = try SFTPStat(sftp: sftp, path: path, statType: .stat)
            } catch where Self.isNoSuchFile(error, sftp: sftp) {
                current = nil
            }
            if let expected {
                guard let current,
                      expected == RemoteFileStamp(size: current.fileSize, modificationTime: current.modificationTime)
                else { throw SFTPConnectionError.modifiedOnServer }
            }

            if current != nil,
               Self.fileType(try SFTPStat(sftp: sftp, path: path, statType: .linkStat)) == .symbolicLink {
                return try write(data, to: path, flags: [.write, .truncate], mode: .serverDefault, restoring: nil)
            }

            let directory = (path as NSString).deletingLastPathComponent
            let name = (path as NSString).lastPathComponent
            let temporaryPrefix = ".\(name).haedit-"
            let temporaryPath = Self.join(directory, temporaryPrefix + UUID().uuidString.prefix(8))
            let mode = current.flatMap { $0.flags.contains(.permissions) ? Self.permissionBits($0) : nil }

            do {
                // Rename keeps the inode, so this stamp still describes the file at `path` afterwards.
                let stamp = try write(
                    data,
                    to: temporaryPath,
                    flags: [.write, .create, .exclusive],
                    mode: mode ?? .serverDefault,
                    restoring: current
                )
                try Self.replace(path, with: temporaryPath, sftp: sftp)
                removeStaleTemporaryFiles(in: directory, prefix: temporaryPrefix, sftp: sftp)
                return stamp
            } catch {
                try? SFTPUnlink(sftp: sftp, filename: temporaryPath)
                throw error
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

    /// Opens `path`, reporting a dead connection as the session error rather than as an SFTP status.
    ///
    /// SwiftSFTP's `SFTPOpen` always wraps a failure as `.sftp(status:)`, even when the cause was a socket error,
    /// and the SFTP status it reports is then stale. The session's last errno tells the two apart.
    private func open(
        _ path: String,
        flags: LibSSH2SFTPFileOpenFlags,
        mode: LibSSH2SFTPPOSIXPermissions,
        type: LibSSH2SFTPOpenType
    ) throws -> LibSSH2SFTPHandle {
        let sftp = try requireSFTP()
        do {
            return try SFTPOpen(sftp: sftp, filename: path, flags: flags, mode: mode, openType: type)
        } catch {
            if let session {
                let sessionError = SessionLastErrno(session: session)
                if case .sftpProtocol = sessionError {} else if sessionError.libssh2Code != 0 {
                    throw sessionError
                }
            }
            throw error
        }
    }

    /// Writes `data` and returns the stamp of exactly what was written, read from the open handle so a
    /// concurrent writer replacing `path` afterwards can't be mistaken for this save.
    ///
    /// - Parameter original: Attributes to copy onto the new file (permission bits, and owner/group when allowed).
    private func write(
        _ data: Data,
        to path: String,
        flags: LibSSH2SFTPFileOpenFlags,
        mode: LibSSH2SFTPPOSIXPermissions,
        restoring original: LibSSH2SFTPAttributes?
    ) throws -> RemoteFileStamp {
        let handle = try open(path, flags: flags, mode: mode, type: .file)
        defer { try? SFTPCloseHandle(handle: handle) }

        var offset = 0
        while offset < data.count {
            let written = try SFTPWrite(handle: handle, data: data[offset ..< min(offset + 32 * 1024, data.count)])
            offset += written
        }

        if let original {
            if original.flags.contains(.permissions) {
                try SFTPFSetStat(
                    handle: handle,
                    attributes: LibSSH2SFTPAttributes(flags: .permissions, permissions: Self.permissionBits(original))
                )
            }
            if original.flags.contains(.uidGID) {
                // Only root (or the owner, for the group) may change these; keep going if the server refuses.
                try? SFTPFSetStat(
                    handle: handle,
                    attributes: LibSSH2SFTPAttributes(flags: .uidGID, uid: original.uid, gid: original.gid)
                )
            }
        }

        // Not every server supports the fsync extension; the rename is what makes the save safe.
        try? SFTPFSync(handle: handle)

        let written = try SFTPFStat(handle: handle)
        return RemoteFileStamp(size: written.fileSize, modificationTime: written.modificationTime)
    }

    /// Deletes temporary files left by earlier saves that were cut off before their rename. Best effort.
    private func removeStaleTemporaryFiles(in directory: String, prefix: String, sftp: LibSSH2SFTP) {
        guard let handle = try? open(directory, flags: [], mode: .serverDefault, type: .directory) else { return }
        var stale: [String] = []
        while let entry = try? SFTPReadDir(handle: handle, maximumNameLength: 4096), !entry.name.isEmpty {
            if entry.name.hasPrefix(prefix) { stale.append(entry.name) }
        }
        try? SFTPCloseHandle(handle: handle)
        for name in stale {
            try? SFTPUnlink(sftp: sftp, filename: Self.join(directory, name))
        }
    }

    private static func permissionBits(_ attributes: LibSSH2SFTPAttributes) -> LibSSH2SFTPPOSIXPermissions {
        LibSSH2SFTPPOSIXPermissions(rawValue: attributes.permissions.rawValue & 0o7777)
    }

    /// Whether a failed path operation means the path doesn't exist (as opposed to a lost connection).
    private static func isNoSuchFile(_ error: Error, sftp: LibSSH2SFTP) -> Bool {
        switch error as? LibSSH2Error {
        case .sftp(let status):
            status == .noSuchFile
        case .sftpProtocol:
            SFTPLastError(sftp: sftp) == .noSuchFile
        default:
            false
        }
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
