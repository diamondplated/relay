import CryptoKit
import Foundation
import Security

/// Where the Google Messages pairing lives between launches: one generic-password
/// item in the login Keychain, never synced to iCloud, and bound to this app's
/// code signature (other apps reading it get a Keychain prompt naming Relay).
///
/// The login Keychain is an ordinary file that Time Machine and Migration
/// Assistant copy, so the session inside it is sealed first with a key that
/// lives in this Mac's Secure Enclave and can't leave it. A copy of the item on
/// any other Mac, or restored from a backup, is unreadable; the owner signs in
/// again there.
///
/// The session is the only secret Relay keeps. Messages, contacts and pictures
/// are held in memory and are gone when the app quits.
public protocol SessionStore: Sendable {
    func load() throws -> String?
    func save(_ session: String) throws
    func delete() throws
    /// Whether what is saved outlives the app.
    var persists: Bool { get }
}

extension SessionStore {
    public var persists: Bool { true }
    /// Whether something is saved, without reading it.
    public func exists() -> Bool { ((try? load()) ?? nil) != nil }
}

public struct KeychainSessionStore: SessionStore {
    public let service: String
    public let account: String

    public init(service: String = "io.github.diamondplated.Relay", account: String = "google-messages-session") {
        self.service = service
        self.account = account
    }

    /// Whether sessions saved here are sealed to this Mac's Secure Enclave.
    public static var sealsToThisMac: Bool { SecureEnclave.isAvailable }

    private var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: false,
        ]
    }

    public func load() throws -> String? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        switch status {
        case errSecSuccess:
            guard let data = item as? Data else { throw VaultError.corrupt }
            if let envelope = try? JSONDecoder().decode(SessionSeal.Envelope.self, from: data) {
                guard let key = try? SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: envelope.key) else {
                    // Sealed on another Mac (a backup or migration): useless here.
                    throw VaultError.otherMac
                }
                let plain = try SessionSeal.open(envelope) { try key.sharedSecretFromKeyAgreement(with: $0) }
                guard let text = String(data: plain, encoding: .utf8) else { throw VaultError.corrupt }
                return text
            }
            // Saved before sealing existed: read it, then seal it in place.
            guard let text = String(data: data, encoding: .utf8) else { throw VaultError.corrupt }
            if Self.sealsToThisMac { try? save(text) }
            return text
        case errSecItemNotFound:
            return nil
        default:
            throw VaultError.keychain(status)
        }
    }

    /// Asks the Keychain whether the item is there without opening it.
    public func exists() -> Bool {
        var query = baseQuery
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
    }

    public func save(_ session: String) throws {
        let data: Data
        if Self.sealsToThisMac {
            let key = try SecureEnclave.P256.KeyAgreement.PrivateKey()
            var envelope = try SessionSeal.seal(Data(session.utf8), to: key.publicKey)
            envelope.key = key.dataRepresentation
            data = try JSONEncoder().encode(envelope)
        } else {
            data = Data(session.utf8)
        }
        let update: [String: Any] = [kSecValueData as String: data]
        let status = SecItemUpdate(baseQuery as CFDictionary, update as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw VaultError.keychain(status) }
        var add = baseQuery
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        add[kSecAttrLabel as String] = "Relay – Google Messages pairing"
        add[kSecAttrDescription as String] = "Relay session (sealed to this Mac)"
        let addStatus = SecItemAdd(add as CFDictionary, nil)
        guard addStatus == errSecSuccess else { throw VaultError.keychain(addStatus) }
    }

    public func delete() throws {
        let status = SecItemDelete(baseQuery as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw VaultError.keychain(status) }
    }
}

/// ECIES over P-256: an ephemeral key agrees a secret with the recipient's
/// public key, HKDF-SHA256 turns it into an AES-256-GCM key, and the session is
/// sealed with that. Only the holder of the private key (here, the Secure
/// Enclave) can open it.
public enum SessionSeal {
    public struct Envelope: Codable, Sendable {
        public var version = 1
        /// The Secure Enclave key's wrapped form, usable only on the Mac that made it.
        public var key = Data()
        public var ephemeral: Data
        /// The recipient's public key, bound into the key derivation.
        public var recipient: Data
        public var box: Data
    }

    private static let info = Data("relay session v1".utf8)

    public static func seal(_ plaintext: Data, to recipient: P256.KeyAgreement.PublicKey) throws -> Envelope {
        let ephemeral = P256.KeyAgreement.PrivateKey()
        let secret = try ephemeral.sharedSecretFromKeyAgreement(with: recipient)
        let ephemeralPublic = ephemeral.publicKey.x963Representation
        let key = secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: ephemeralPublic + recipient.x963Representation,
                                                 sharedInfo: info, outputByteCount: 32)
        guard let box = try AES.GCM.seal(plaintext, using: key).combined else { throw VaultError.corrupt }
        return Envelope(ephemeral: ephemeralPublic, recipient: recipient.x963Representation, box: box)
    }

    public static func open(_ envelope: Envelope,
                            agree: (P256.KeyAgreement.PublicKey) throws -> SharedSecret) throws -> Data {
        guard envelope.version == 1 else { throw VaultError.corrupt }
        do {
            let ephemeral = try P256.KeyAgreement.PublicKey(x963Representation: envelope.ephemeral)
            let secret = try agree(ephemeral)
            let key = secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: envelope.ephemeral + envelope.recipient,
                                                     sharedInfo: info, outputByteCount: 32)
            return try AES.GCM.open(AES.GCM.SealedBox(combined: envelope.box), using: key)
        } catch let error as VaultError {
            throw error
        } catch {
            throw VaultError.corrupt
        }
    }
}
public enum VaultError: Error, LocalizedError, Equatable {
    case keychain(OSStatus)
    case corrupt
    case otherMac

    public var errorDescription: String? {
        switch self {
        case .keychain(let status):
            let message = SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)"
            return "The Keychain refused: \(message)"
        case .corrupt:
            return "The saved pairing couldn't be read."
        case .otherMac:
            return "The saved pairing was made on another Mac and can't be used here. Sign in again."
        }
    }
}

/// An in-memory store for tests and previews.
public final class MemorySessionStore: SessionStore, @unchecked Sendable {
    private let lock = NSLock()
    private var value: String?

    public init(_ value: String? = nil) {
        self.value = value
    }

    public func load() throws -> String? {
        lock.withLock { value }
    }

    public func save(_ session: String) throws {
        lock.withLock { value = session }
    }

    public func delete() throws {
        lock.withLock { value = nil }
    }

    public var persists: Bool { false }
}
