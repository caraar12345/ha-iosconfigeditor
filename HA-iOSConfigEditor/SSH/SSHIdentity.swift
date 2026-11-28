import CryptoKit
import Foundation
import LocalAuthentication
import Observation
import SwiftSFTP

/// How a connection proves the user's identity. Built just before connecting and handed to the SFTP worker queue.
nonisolated enum SSHCredential: Sendable {
    case password(String)
    /// PEM / PKCS#8 / OpenSSH private key text; libssh2 parses it in memory.
    case privateKey(pem: String, passphrase: String?)
    /// A key that cannot be exported. libssh2 sends `publicKeyBlob` and calls `sign` with the data to sign.
    case externalSigner(publicKeyBlob: Data, sign: @Sendable (Data) throws -> Data)
}

/// Metadata for a stored SSH key. Secret material lives in the Keychain under ``keychainAccount``.
struct SSHIdentity: Codable, Identifiable, Hashable {
    enum Kind: String, Codable {
        /// P-256 key generated inside the Secure Enclave; the Keychain holds an opaque, device-bound blob.
        case secureEnclave
        /// Private key text (generated in-app or pasted) stored in the Keychain.
        case privateKey
    }

    var id = UUID()
    var name: String
    var kind: Kind
    /// `authorized_keys` line, shown so the user can install it on the server.
    var publicKey: String
    var createdAt = Date()

    nonisolated var keychainAccount: String { "identity.\(id.uuidString)" }
    nonisolated var passphraseAccount: String { "identity.\(id.uuidString).passphrase" }
}

enum SSHIdentityError: LocalizedError {
    case secureEnclaveUnavailable
    case invalidPrivateKey
    case missingSecret
    case identityNotFound

    var errorDescription: String? {
        switch self {
        case .secureEnclaveUnavailable:
            "This device has no Secure Enclave available (the Simulator doesn't). Generate an Ed25519 key or paste one instead."
        case .invalidPrivateKey:
            "That doesn't look like a private key SSH can use, or the passphrase is wrong. Paste the whole file including the BEGIN/END lines."
        case .missingSecret:
            "The key's secret material is missing from the Keychain. Delete this key and create it again."
        case .identityNotFound:
            "The SSH key this server signs in with has been deleted. Edit the server and choose another key or a password."
        }
    }
}

/// Stores SSH identities: metadata as JSON in Application Support, secrets in the Keychain.
@Observable
final class IdentityStore {
    private(set) var identities: [SSHIdentity] = []

    private let fileURL = URL.applicationSupportDirectory.appending(path: "identities.json")

    init() {
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode([SSHIdentity].self, from: data) {
            identities = decoded
        }
    }

    static var isSecureEnclaveAvailable: Bool { SecureEnclave.isAvailable }

    func identity(withID id: UUID) -> SSHIdentity? {
        identities.first { $0.id == id }
    }

    /// Generates a P-256 key inside the Secure Enclave. Each use requires Face ID / Touch ID / passcode.
    func generateSecureEnclaveKey(name: String) throws {
        guard SecureEnclave.isAvailable else { throw SSHIdentityError.secureEnclaveUnavailable }

        var error: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(
            nil,
            kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            [.privateKeyUsage, .userPresence],
            &error
        ) else {
            throw error!.takeRetainedValue() as Error
        }

        let key = try SecureEnclave.P256.Signing.PrivateKey(accessControl: access)
        let blob = SSHWire.ecdsaP256PublicKeyBlob(x963: key.publicKey.x963Representation)
        let identity = SSHIdentity(
            name: name,
            kind: .secureEnclave,
            publicKey: SSHWire.ecdsaP256AuthorizedKeyLine(blob: blob, comment: Self.comment(for: name))
        )
        // `dataRepresentation` is an encrypted handle only this device's Secure Enclave can use.
        try add(identity) {
            try Keychain.set(key.dataRepresentation, for: identity.keychainAccount)
        }
    }

    /// Generates an Ed25519 key in software (works everywhere, including the Simulator).
    func generateEd25519Key(name: String) throws {
        let pair = try AsymmetricCryptography.EdDSA.Ed25519.generateKeyPair()
        let pem = try pair.privateKey.encode(format: .openSSH)
        let publicKey = try pair.publicKey.encode(format: .openSSH)
        try storePrivateKey(name: name, pem: pem, passphrase: nil, publicKey: publicKey)
    }

    /// Imports a pasted private key (OpenSSH, PEM or PKCS#8; RSA, ECDSA or Ed25519).
    func importPrivateKey(name: String, pem: String, passphrase: String?) throws {
        let pem = pem.trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
        let passphrase = passphrase?.isEmpty == true ? nil : passphrase
        guard PrivateKeyString(representation: pem, passphrase: passphrase).isValidForSSH else {
            throw SSHIdentityError.invalidPrivateKey
        }
        let publicKey = (try? PrivateKey(string: pem, passphrase: passphrase).publicKey.encode(format: .openSSH))
            ?? "(public key unavailable)"
        try storePrivateKey(name: name, pem: pem, passphrase: passphrase, publicKey: publicKey)
    }

    func delete(_ identity: SSHIdentity) throws {
        try commit(identities.filter { $0.id != identity.id })
        Keychain.delete(identity.keychainAccount)
        Keychain.delete(identity.passphraseAccount)
    }

    /// Loads the secret material for `identity` and wraps it as a credential for the SFTP layer.
    func credential(for identity: SSHIdentity) throws -> SSHCredential {
        guard let secret = try Keychain.data(for: identity.keychainAccount) else {
            throw SSHIdentityError.missingSecret
        }

        switch identity.kind {
        case .privateKey:
            let passphrase = try Keychain.string(for: identity.passphraseAccount)
            return .privateKey(pem: String(decoding: secret, as: UTF8.self), passphrase: passphrase)

        case .secureEnclave:
            let context = LAContext()
            context.localizedReason = "Sign in to your server with \(identity.name)"
            let key = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: secret, authenticationContext: context)
            let blob = SSHWire.ecdsaP256PublicKeyBlob(x963: key.publicKey.x963Representation)
            return .externalSigner(publicKeyBlob: blob) { data in
                // ecdsa-sha2-nistp256 signs SHA-256(data); CryptoKit hashes `data` with SHA-256 for us.
                // This blocks on the SFTP worker queue while the system shows the Face ID / passcode prompt.
                let signature = try key.signature(for: data)
                return SSHWire.ecdsaSignatureBlob(raw: signature.rawRepresentation)
            }
        }
    }

    // MARK: - Private

    private func storePrivateKey(name: String, pem: String, passphrase: String?, publicKey: String) throws {
        let identity = SSHIdentity(name: name, kind: .privateKey, publicKey: publicKey)
        try add(identity) {
            try Keychain.set(pem, for: identity.keychainAccount)
            if let passphrase {
                try Keychain.set(passphrase, for: identity.passphraseAccount)
            }
        }
    }

    /// Stores the identity's secrets, then its metadata. If either step fails, the secrets just written are
    /// removed and `identities` is left unchanged, so no half-created key is left behind.
    private func add(_ identity: SSHIdentity, storingSecrets storeSecrets: () throws -> Void) throws {
        do {
            try storeSecrets()
            try commit(identities + [identity])
        } catch {
            Keychain.delete(identity.keychainAccount)
            Keychain.delete(identity.passphraseAccount)
            throw error
        }
    }

    /// Writes `updated` to disk and only then publishes it, so a failed write leaves `identities` unchanged.
    private func commit(_ updated: [SSHIdentity]) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(updated).write(to: fileURL, options: .atomic)
        identities = updated
    }

    private static func comment(for name: String) -> String {
        let slug = name.lowercased().replacing(/[^a-z0-9]+/, with: "-")
        return "ha-config-editor-\(slug)"
    }
}
