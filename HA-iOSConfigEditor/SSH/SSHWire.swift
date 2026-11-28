import Foundation

/// Encoders for the SSH binary wire format (RFC 4251 §5) — just enough to describe an
/// `ecdsa-sha2-nistp256` public key and signature (RFC 5656) produced by the Secure Enclave.
nonisolated enum SSHWire {
    static let ecdsaP256KeyType = "ecdsa-sha2-nistp256"
    private static let ecdsaP256Curve = "nistp256"

    /// `string`: uint32 big-endian length followed by the bytes.
    static func string(_ bytes: Data) -> Data {
        var out = Data()
        var length = UInt32(bytes.count).bigEndian
        withUnsafeBytes(of: &length) { out.append(contentsOf: $0) }
        out.append(bytes)
        return out
    }

    static func string(_ text: String) -> Data {
        string(Data(text.utf8))
    }

    /// `mpint`: a two's-complement big-endian integer. For an unsigned magnitude this means stripping leading zero
    /// bytes and prepending a single 0x00 when the high bit is set, so the value isn't read as negative.
    static func mpint(unsigned magnitude: Data) -> Data {
        var bytes = Data(magnitude.drop { $0 == 0 })
        if let first = bytes.first, first & 0x80 != 0 {
            bytes.insert(0, at: 0)
        }
        return string(bytes)
    }

    /// Public key blob as it appears (base64-encoded) in `authorized_keys`.
    ///
    /// - Parameter x963: Uncompressed SEC1 point (`0x04 || X || Y`), i.e. CryptoKit's `x963Representation`.
    static func ecdsaP256PublicKeyBlob(x963: Data) -> Data {
        string(ecdsaP256KeyType) + string(ecdsaP256Curve) + string(x963)
    }

    /// The `ecdsa_signature_blob` (RFC 5656 §3.1.2): `mpint r || mpint s`.
    ///
    /// libssh2 wraps this in the outer `string(algorithm) || string(blob)` itself, so the sign callback returns only
    /// this inner part.
    ///
    /// - Parameter raw: CryptoKit's `rawRepresentation` (`r || s`, 32 bytes each for P-256).
    static func ecdsaSignatureBlob(raw: Data) -> Data {
        let half = raw.count / 2
        let r = raw.prefix(half)
        let s = raw.suffix(from: raw.startIndex + half)
        return mpint(unsigned: Data(r)) + mpint(unsigned: Data(s))
    }

    /// One-line OpenSSH public key for a P-256 blob, ready to paste into `authorized_keys`.
    static func ecdsaP256AuthorizedKeyLine(blob: Data, comment: String) -> String {
        "\(ecdsaP256KeyType) \(blob.base64EncodedString()) \(comment)"
    }
}
