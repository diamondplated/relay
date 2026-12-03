import CryptoKit
import Foundation
@testable import RelayCore
import Testing

private let minute: Int64 = 60_000
private let base: Int64 = 1_780_000_000_000

private func message(_ id: String, from participant: String, at offset: Int64, system: Bool = false,
                     tmpID: String? = nil) -> Message {
    Message(id: id, tmpID: tmpID, conversationID: "c", participantID: participant, fromMe: participant == "me",
            timestamp: base + offset, status: participant == "me" ? .delivered : .received, text: id,
            isSystem: system)
}

private var utc: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
}

@Suite struct LayoutTests {
    @Test func runsFromOneSenderJoin() {
        let rows = MessageLayout.rows(for: [
            message("a", from: "p1", at: 0),
            message("b", from: "p1", at: minute),
            message("c", from: "p1", at: 2 * minute),
            message("d", from: "me", at: 3 * minute),
        ], isGroup: false, calendar: utc)
        #expect(rows.map(\.position) == [.first, .middle, .last, .single])
    }

    @Test func aPauseLongerThanTheWindowBreaksTheRun() {
        let rows = MessageLayout.rows(for: [
            message("a", from: "p1", at: 0),
            message("b", from: "p1", at: MessageLayout.groupingWindow + 1),
        ], isGroup: false, calendar: utc)
        #expect(rows.map(\.position) == [.single, .single])
    }

    @Test func anHourGapGetsASeparatorAndBreaksTheRun() {
        let rows = MessageLayout.rows(for: [
            message("a", from: "p1", at: 0),
            message("b", from: "p1", at: MessageLayout.separatorGap + 1),
        ], isGroup: false, calendar: utc)
        #expect(rows[0].daySeparator != nil)
        #expect(rows[1].daySeparator != nil)
        #expect(rows.map(\.position) == [.single, .single])
    }

    @Test func systemMessagesNeverJoin() {
        let rows = MessageLayout.rows(for: [
            message("a", from: "p1", at: 0),
            message("s", from: "p1", at: minute / 2, system: true),
            message("b", from: "p1", at: minute),
        ], isGroup: false, calendar: utc)
        #expect(rows.map(\.position) == [.single, .single, .single])
    }

    @Test func senderNameShowsOnceAtTheTopOfAGroupRun() {
        let rows = MessageLayout.rows(for: [
            message("a", from: "p1", at: 0),
            message("b", from: "p1", at: minute),
            message("c", from: "p2", at: 2 * minute),
            message("d", from: "me", at: 3 * minute),
        ], isGroup: true, calendar: utc)
        #expect(rows.map(\.showsSender) == [true, false, true, false])
    }

    @Test func statusShowsOnlyUnderTheLastOutgoing() {
        let rows = MessageLayout.rows(for: [
            message("a", from: "me", at: 0),
            message("b", from: "p1", at: minute),
            message("c", from: "me", at: 2 * minute),
            message("d", from: "p1", at: 3 * minute),
        ], isGroup: false, calendar: utc)
        #expect(rows.map(\.showsStatus) == [false, false, true, false])
    }
}

@Suite @MainActor struct MergeTests {
    @Test func aConfirmedSendReplacesItsPendingCopy() {
        let pending = message("tmp-1", from: "me", at: minute)
        let confirmed = message("real-1", from: "me", at: minute, tmpID: "tmp-1")
        let merged = RelayModel.merge([message("a", from: "p1", at: 0), pending], [confirmed])
        #expect(merged.map(\.id) == ["a", "real-1"])
    }

    @Test func mergeDedupesAndSortsByTime() {
        let older = message("old", from: "p1", at: 0)
        let newer = message("new", from: "p1", at: minute)
        var edited = newer
        edited.text = "edited"
        let merged = RelayModel.merge([newer], [older, edited])
        #expect(merged.map(\.id) == ["old", "new"])
        #expect(merged.last?.text == "edited")
    }
}

@Suite struct FormattingTests {
    @Test func initials() {
        #expect(RelayFormat.initials("Maya Fernández") == "MF")
        #expect(RelayFormat.initials("Dad") == "D")
    }
}

/// An in-memory helper: the test plays the Go side.
private final class FakeTransport: LineTransport, @unchecked Sendable {
    let lines: AsyncStream<Data>
    private let continuation: AsyncStream<Data>.Continuation
    private let lock = NSLock()
    private var _sent: [Data] = []
    var sent: [Data] { lock.withLock { _sent } }

    init() {
        var continuation: AsyncStream<Data>.Continuation!
        lines = AsyncStream { continuation = $0 }
        self.continuation = continuation
    }

    func send(_ line: Data) throws { lock.withLock { _sent.append(line) } }
    func close() { continuation.finish() }
    func reply(_ json: String) { continuation.yield(Data(json.utf8)) }
}

@Suite struct ConnectionTests {
    private func waitForSend(_ transport: FakeTransport, count: Int) async throws {
        for _ in 0..<200 where transport.sent.count < count {
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    @Test func aResponseResolvesItsRequestAndEventsStream() async throws {
        let transport = FakeTransport()
        let connection = HelperConnection(transport: transport)
        await connection.run()
        async let answer = connection.request("status", as: [String: String].self)
        try await waitForSend(transport, count: 1)
        let frame = try #require(try JSONSerialization.jsonObject(with: transport.sent[0]) as? [String: Any])
        #expect(frame["method"] as? String == "status")
        transport.reply(#"{"event":"typing","data":{"x":1}}"#)
        transport.reply(#"{"id":\#(frame["id"] as! Int),"result":{"state":"ready"}}"#)
        #expect(try await answer == ["state": "ready"])
        var iterator = connection.events.makeAsyncIterator()
        #expect(await iterator.next()?.name == "typing")
    }

    @Test func anErrorFrameThrowsItsCode() async throws {
        let transport = FakeTransport()
        let connection = HelperConnection(transport: transport)
        await connection.run()
        async let answer: Void = connection.call("conversations.list")
        try await waitForSend(transport, count: 1)
        transport.reply(#"{"id":1,"error":{"code":"not_paired","message":"no"}}"#)
        do {
            try await answer
            Issue.record("expected not_paired")
        } catch let error as HelperError {
            #expect(error.code == "not_paired")
        }
    }

    @Test func theHelperGoingAwayFailsWhatIsPending() async throws {
        let transport = FakeTransport()
        let connection = HelperConnection(transport: transport)
        await connection.run()
        async let answer: Void = connection.call("status")
        try await waitForSend(transport, count: 1)
        transport.close()
        do {
            try await answer
            Issue.record("expected helper_exited")
        } catch let error as HelperError {
            #expect(error.code == "helper_exited")
        }
    }
}

@Suite struct VaultTests {
    @Test func memoryStoreRoundTrips() throws {
        let store = MemorySessionStore()
        try store.save("abc")
        #expect(try store.load() == "abc")
        try store.delete()
        #expect(try store.load() == nil)
    }
}

@Suite struct SealTests {
    @Test func sealedSessionOpensOnlyWithItsKey() throws {
        let key = P256.KeyAgreement.PrivateKey()
        let envelope = try SessionSeal.seal(Data("secret session".utf8), to: key.publicKey)
        #expect(!envelope.box.isEmpty)
        #expect(envelope.box.range(of: Data("secret".utf8)) == nil)
        let opened = try SessionSeal.open(envelope) { try key.sharedSecretFromKeyAgreement(with: $0) }
        #expect(String(decoding: opened, as: UTF8.self) == "secret session")

        let stranger = P256.KeyAgreement.PrivateKey()
        #expect(throws: VaultError.corrupt) {
            try SessionSeal.open(envelope) { try stranger.sharedSecretFromKeyAgreement(with: $0) }
        }
    }

    @Test func tamperingIsCaught() throws {
        let key = P256.KeyAgreement.PrivateKey()
        var envelope = try SessionSeal.seal(Data("secret".utf8), to: key.publicKey)
        envelope.box[envelope.box.count - 1] ^= 1
        #expect(throws: VaultError.corrupt) {
            try SessionSeal.open(envelope) { try key.sharedSecretFromKeyAgreement(with: $0) }
        }
    }
}

@Suite struct SplitterTests {
    @Test func linesSplitAcrossChunks() {
        let splitter = LineSplitter()
        #expect(splitter.feed(Data("ab".utf8)).isEmpty)
        #expect(splitter.feed(Data("c\nde\n\nf".utf8)).map { String(decoding: $0, as: UTF8.self) } == ["abc", "de"])
        #expect(splitter.feed(Data("g\n".utf8)).map { String(decoding: $0, as: UTF8.self) } == ["fg"])
    }

    @Test func aBigLineInSmallChunksStaysFast() {
        let splitter = LineSplitter()
        let chunk = Data(repeating: 0x61, count: 64 * 1024)
        let start = Date()
        for _ in 0..<1600 { #expect(splitter.feed(chunk).isEmpty) }   // ~100 MB
        let lines = splitter.feed(Data("\n".utf8))
        #expect(lines.first?.count == 1600 * 64 * 1024)
        #expect(Date().timeIntervalSince(start) < 20)
    }
}

/// A helper that answers every request; `sendsCodes` decides whether pair.qr
/// is followed by a code, or by nothing, as a stuck helper would do.
private final class ScriptedHelper: LineTransport, @unchecked Sendable {
    let lines: AsyncStream<Data>
    private let continuation: AsyncStream<Data>.Continuation
    private let sendsCodes: Bool
    private let pairsGoogle: Bool

    init(sendsCodes: Bool, pairsGoogle: Bool = false) {
        self.sendsCodes = sendsCodes
        self.pairsGoogle = pairsGoogle
        var continuation: AsyncStream<Data>.Continuation!
        lines = AsyncStream { continuation = $0 }
        self.continuation = continuation
    }

    func send(_ line: Data) throws {
        guard let frame = try JSONSerialization.jsonObject(with: line) as? [String: Any],
              let id = frame["id"] as? Int, let method = frame["method"] as? String else { return }
        let result = method == "start" ? #"{"state":"unpaired"}"# : "{}"
        continuation.yield(Data(#"{"id":\#(id),"result":\#(result)}"#.utf8))
        if method == "pair.google" {
            continuation.yield(Data((pairsGoogle ? #"{"event":"pair.done","data":{}}"#
                : #"{"event":"pair.failed","data":{"code":"no_phone_found","message":"x"}}"#).utf8))
        }
        if method == "pair.qr", sendsCodes {
            continuation.yield(Data(#"{"event":"pair.qr","data":{"url":"https://example.invalid/code"}}"#.utf8))
        }
    }

    func close() { continuation.finish() }
}

@Suite @MainActor struct QRPairingTests {
    private func waitForStart(_ model: RelayModel) async throws {
        for _ in 0..<200 where model.phase != .signedOut {
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    @Test func aStuckHelperIsReplacedAndTheCodeArrives() async throws {
        var made = 0
        let model = RelayModel(store: MemorySessionStore()) {
            made += 1
            return ScriptedHelper(sendsCodes: made > 1)
        }
        model.qrDeadline = .milliseconds(200)
        model.start()
        try await waitForStart(model)
        await model.pairWithQR()
        #expect(made == 2)
        #expect(model.phase == .scanning(code: "https://example.invalid/code"))
        #expect(model.pairingError == nil)
    }

    @Test func twoStuckHelpersEndInAnError() async throws {
        var made = 0
        let model = RelayModel(store: MemorySessionStore()) {
            made += 1
            return ScriptedHelper(sendsCodes: false)
        }
        model.qrDeadline = .milliseconds(200)
        model.start()
        try await waitForStart(model)
        await model.pairWithQR()
        #expect(made == 3)
        #expect(model.phase == .signedOut)
        #expect(model.pairingError?.contains("pairing code") == true)
    }
}

@Suite struct SignInRetryTests {
    @Test func onlyPassingFailuresKeepTheSignIn() {
        for code in ["incorrect_emoji", "pairing_cancelled", "pairing_timeout", "phone_not_responding"] {
            #expect(RelayModel.retryKeepsSignIn(code: code), "\(code)")
        }
        for code in ["no_phone_found", "auth_expired", "pairing_failed", "internal", nil] as [String?] {
            #expect(!RelayModel.retryKeepsSignIn(code: code), "\(code ?? "nil")")
        }
    }
}

@Suite struct GoogleAccountTests {
    private func cookie(_ name: String, _ domain: String, secure: Bool = true, path: String = "/") -> HTTPCookie {
        var props: [HTTPCookiePropertyKey: Any] = [.name: name, .value: "v-\(name)", .domain: domain, .path: path]
        if secure { props[.secure] = "TRUE" }
        return HTTPCookie(properties: props)!
    }

    @Test func theHeaderCarriesOnlyCookiesForThatHost() {
        let header = GoogleAccount.cookieHeader([
            cookie("SID", ".google.com"),
            cookie("LSID", "accounts.google.com"),
            cookie("OSID", "messages.google.com"),
            cookie("PLAIN", ".google.com", secure: false),
            cookie("EVIL", ".google.com.evil.example"),
            cookie("ELSEWHERE", ".google.com", path: "/signin"),
        ], for: GoogleAccount.listURL)
        #expect(header.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }.sorted()
                == ["LSID=v-LSID", "PLAIN=v-PLAIN", "SID=v-SID"])
    }

    @Test func aPlusInTheEmailSurvives() {
        let url = GoogleAccount.signInURL(hint: "pat+work@example.com")
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
        #expect(url.absoluteString.contains("Email=pat%2Bwork@example.com"))
        #expect(items.first { $0.name == "Email" }?.value == "pat+work@example.com")
        #expect(items.first { $0.name == "continue" }?.value == "https://messages.google.com/web/conversations")
        #expect(!GoogleAccount.signInURL(hint: nil).absoluteString.contains("Email"))
    }

    @Test func theFirstAccountIsTheSignedInOne() {
        let body = Data(#"["gaia.l.a.r",[["gaia.l.a",1,"Pat","pat@example.com","",1,1,0]]]"#.utf8)
        #expect(GoogleAccount.parseList(body) == "pat@example.com")
        #expect(GoogleAccount.parseList(Data(#"["gaia.l.a.r",[]]"#.utf8)) == nil)
        #expect(GoogleAccount.parseList(Data("<html>".utf8)) == nil)
    }
}

/// A store that remembers, as the Keychain would, without touching it.
private final class RememberingStore: SessionStore, @unchecked Sendable {
    var value: String?
    init(_ value: String? = nil) { self.value = value }
    func load() throws -> String? { value }
    func save(_ session: String) throws { value = session }
    func delete() throws { value = nil }
}

@Suite @MainActor struct RememberedAccountTests {
    private func model(pairs: Bool, accounts: RememberingStore) async throws -> RelayModel {
        let model = RelayModel(store: MemorySessionStore(), accountStore: accounts) {
            ScriptedHelper(sendsCodes: false, pairsGoogle: pairs)
        }
        model.start()
        for _ in 0..<200 where model.phase != .signedOut { try await Task.sleep(for: .milliseconds(5)) }
        return model
    }

    @Test func aPairingRemembersTheAccount() async throws {
        let accounts = RememberingStore()
        let model = try await model(pairs: true, accounts: accounts)
        await model.pair(cookies: ["SID": "x"], account: "pat@example.com")
        for _ in 0..<200 where model.phase != .connecting { try await Task.sleep(for: .milliseconds(5)) }
        #expect(accounts.value == "pat@example.com")
        #expect(model.rememberedAccount == "pat@example.com")
    }

    @Test func aFailedPairingRemembersNothing() async throws {
        let accounts = RememberingStore()
        let model = try await model(pairs: false, accounts: accounts)
        await model.pair(cookies: ["SID": "x"], account: "wrong@example.com")
        for _ in 0..<200 where model.phase != .signedOut { try await Task.sleep(for: .milliseconds(5)) }
        #expect(accounts.value == nil)
        #expect(model.rememberedAccount == nil)
    }

    @Test func signingOutForgetsIt() async throws {
        let accounts = RememberingStore("pat@example.com")
        let model = try await model(pairs: true, accounts: accounts)
        #expect(model.rememberedAccount == "pat@example.com")
        await model.signOut()
        #expect(accounts.value == nil)
        #expect(model.rememberedAccount == nil)
    }
}

@Suite struct BrowserHandoffTests {
    /// Runs the extension's own `seal` under Node, the way Chrome would.
    private func sealWithExtension(token: String, id: String, json: String) throws -> String? {
        let path = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        let node = (path + ["/opt/homebrew/bin", "/usr/local/bin"]).map { $0 + "/node" }
            .first { FileManager.default.isExecutableFile(atPath: $0) }
        guard let node else { return nil }
        let extensionDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("browser/chrome")
        let script = """
            globalThis.chrome = { runtime: { onMessage: { addListener() {} } } };
            const { seal, code, unbase64url } = await import(process.argv[1] + "/background.js");
            const [pub, id] = process.argv[2].split(".");
            const box = await seal(unbase64url(pub), id, new TextEncoder().encode(process.argv[3]));
            process.stdout.write(box + " " + await code(process.argv[2]));
            """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: node)
        process.arguments = ["--input-type=module", "-e", script, extensionDir.path, token, json]
        let out = Pipe()
        process.standardOutput = out
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    }

    private func token(_ handoff: BrowserHandoff) -> String {
        String(handoff.startURL.fragment!.dropFirst("relay=".count))
    }

    @Test func whatTheExtensionSealsOnlyThisHandoffOpens() throws {
        let handoff = BrowserHandoff()
        let json = #"{"id":"\#(handoff.id)","cookies":{"SAPISID":"s","OSID":"o"},"account":"pat@example.com"}"#
        guard let output = try sealWithExtension(token: token(handoff), id: handoff.id, json: json) else {
            Issue.record("node is needed to run the extension's sealing")
            return
        }
        let box = String(output.split(separator: " ")[0])
        // The banner in Chrome and Relay's step show the same four letters.
        #expect(String(output.split(separator: " ")[1]) == handoff.code)
        let url = URL(string: "relay://pair?id=\(handoff.id)&box=\(box)")!
        let opened = try handoff.open(url)
        #expect(opened.cookies == ["SAPISID": "s", "OSID": "o"])
        #expect(opened.account == "pat@example.com")
        #expect(!box.contains("SAPISID"))

        // Another Relay's handoff, or this one's id on another box, opens nothing.
        let stranger = BrowserHandoff()
        #expect(throws: BrowserHandoff.Failure.unreadable) { try stranger.open(url) }
        // Change one character well inside the sealed part (the last one can
        // carry only padding bits).
        var characters = Array(box)
        let spot = characters.count - 30
        characters[spot] = characters[spot] == "A" ? "B" : "A"
        let tampered = String(characters)
        #expect(throws: BrowserHandoff.Failure.unreadable) {
            try handoff.open(URL(string: "relay://pair?id=\(handoff.id)&box=\(tampered)")!)
        }
    }

    @Test func theStartAddressCarriesOnlyThePublicKey() {
        let handoff = BrowserHandoff()
        let url = handoff.startURL
        #expect(url.host() == "messages.google.com")
        #expect(url.query == nil)
        #expect(token(handoff).range(of: #"^[A-Za-z0-9_-]{87}\.[A-Za-z0-9_-]{22}$"#, options: .regularExpression) != nil)
    }
}

@Suite @MainActor struct BrowserSignInTests {
    @Test func aLinkWithNothingWaitingIsIgnored() async {
        let model = RelayModel(store: MemorySessionStore()) { ScriptedHelper(sendsCodes: false) }
        await model.receiveBrowserSignIn(URL(string: "relay://pair?id=x&box=a.b.c")!)
        #expect(model.pairingError == nil)
        #expect(model.browserHandoff == nil)
    }

    @Test func junkIsRefusedAndTheWaitGoesOn() async {
        let model = RelayModel(store: MemorySessionStore()) { ScriptedHelper(sendsCodes: false) }
        let start = model.startBrowserSignIn()
        #expect(start.host() == "messages.google.com")
        let id = model.browserHandoff!.id
        #expect(await model.receiveBrowserSignIn(URL(string: "relay://pair?id=other&box=a.b.c")!) == false)
        #expect(model.pairingError?.contains("couldn't read") == true)
        #expect(await model.receiveBrowserSignIn(URL(string: "relay://pair?id=\(id)&box=a.b.c")!) == false)
        #expect(model.pairingError?.contains("couldn't read") == true)
        #expect(model.browserHandoff?.id == id)
        model.cancelBrowserSignIn()
        #expect(model.browserHandoff == nil)
    }
}
