import CryptoKit
import Foundation

/// Signing in with Chrome, where passkeys work, and handing the sign-in back.
///
/// Relay makes a key pair that lives only in memory and only for one handoff,
/// and opens Messages for web in Chrome with the public half in the address's
/// fragment (which never reaches a server). Relay's Chrome extension seals the
/// sign-in's cookies to that key (ECDH P-256, HKDF-SHA256, AES-256-GCM) and opens
/// `relay://pair?…` with the result. Only this waiting Relay can open it, the
/// handoff's id ties it to this attempt, and the key is gone once it has.
public struct BrowserHandoff: Sendable {
    public static let info = Data("relay browser handoff v1".utf8)

    /// As long as the extension keeps its half.
    public static let lifetime: TimeInterval = 10 * 60

    public let id: String
    private let key: P256.KeyAgreement.PrivateKey
    private let started: Date

    public init(now: Date = Date()) {
        key = P256.KeyAgreement.PrivateKey()
        id = Self.base64url(Data((0..<16).map { _ in UInt8.random(in: .min ... .max) }))
        started = now
    }

    public var isExpired: Bool { Date().timeIntervalSince(started) > Self.lifetime }

    /// A short code Relay and the extension's banner both show, so a page that
    /// swapped in its own key would show a different one.
    public var code: String { Self.code(forID: id) }

    static func code(forID id: String) -> String {
        let digest = SHA256.hash(data: Data(id.utf8))
        let letters = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")
        return String(digest.prefix(4).map { letters[Int($0) % letters.count] })
    }

    /// Messages for web, with this handoff's public key and id in the fragment.
    public var startURL: URL {
        let token = Self.base64url(key.publicKey.x963Representation) + "." + id
        return URL(string: "https://messages.google.com/web/authentication#relay=\(token)")!
    }

    public struct Contents: Decodable, Sendable {
        public var id: String
        public var cookies: [String: String]
        public var account: String?
    }

    public enum Failure: Error, Equatable {
        case notForThisHandoff, unreadable
    }

    /// Opens what the extension sent: `relay://pair?id=…&box=<ephemeral>.<iv>.<sealed>`.
    public func open(_ url: URL) throws -> Contents {
        guard url.scheme == "relay", url.host() == "pair",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let sentID = items.first(where: { $0.name == "id" })?.value,
              let box = items.first(where: { $0.name == "box" })?.value else { throw Failure.unreadable }
        let parts = box.split(separator: ".").map { Self.unbase64url(String($0)) }
        guard parts.count == 3, let ephemeralBytes = parts[0], let iv = parts[1], let sealed = parts[2],
              sealed.count > 16 else { throw Failure.unreadable }
        do {
            let ephemeral = try P256.KeyAgreement.PublicKey(x963Representation: ephemeralBytes)
            let secret = try key.sharedSecretFromKeyAgreement(with: ephemeral)
            let salt = ephemeral.x963Representation + key.publicKey.x963Representation
            let symmetric = secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: salt,
                                                           sharedInfo: Self.info, outputByteCount: 32)
            let sealedBox = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: iv),
                                                  ciphertext: sealed.dropLast(16), tag: sealed.suffix(16))
            // Opened with this handoff's own id: a box for another id fails here.
            let plain = try AES.GCM.open(sealedBox, using: symmetric, authenticating: Data(id.utf8))
            guard sentID == id else { throw Failure.notForThisHandoff }
            let contents = try JSONDecoder().decode(Contents.self, from: plain)
            guard contents.id == id, !contents.cookies.isEmpty else { throw Failure.notForThisHandoff }
            return contents
        } catch let failure as Failure {
            throw failure
        } catch {
            throw Failure.unreadable
        }
    }

    static func base64url(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    static func unbase64url(_ text: String) -> Data? {
        var base = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base += String(repeating: "=", count: (4 - base.count % 4) % 4)
        return Data(base64Encoded: base)
    }
}
