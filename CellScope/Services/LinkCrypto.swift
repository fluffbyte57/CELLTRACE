#if canImport(CryptoKit)
import CommonCrypto
import CryptoKit
import Foundation

/// Encryption shared with the Android app (Secure.java). One AES-256 key comes from the pairing code, and each
/// message is tied to its own connection, so a recorded one cannot be played back.
enum LinkCrypto {
    enum Failure: Error { case key }
    static let hello = 16, nonce = 12, limit = 2_000_000

    /// Deliberately slow, to make guessing codes expensive.
    static func key(code: String) throws -> SymmetricKey {
        let normal = Array(code.uppercased().utf8.filter { (48...57).contains($0) || (65...90).contains($0) }).map { CChar(bitPattern: $0) }
        let salt = Array("CellScope link v1".utf8)
        var out = [UInt8](repeating: 0, count: 32)
        let status = CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), normal, normal.count, salt, salt.count,
                                          CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 200_000, &out, out.count)
        guard status == kCCSuccess else { throw Failure.key }
        return SymmetricKey(data: out)
    }

    static func ask(_ command: String, key: SymmetricKey, hello: Data) throws -> Data {
        // The default nonce is random, so `combined` is always available.
        guard let box = try AES.GCM.seal(Data(command.utf8), using: key, authenticating: Data("ask".utf8) + hello).combined else { throw Failure.key }
        return box
    }

    static func answer(_ box: Data, key: SymmetricKey, hello: Data, ask: Data) throws -> String {
        let context = Data("answer".utf8) + hello + ask.prefix(nonce)
        return String(decoding: try AES.GCM.open(.init(combined: box), using: key, authenticating: context), as: UTF8.self)
    }
}
#endif
