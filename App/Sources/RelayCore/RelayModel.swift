import Foundation
import Observation

/// Where the app is in its life: signed out, pairing, or talking to the phone.
public enum Phase: Equatable, Sendable {
    case launching
    /// No pairing. Show the welcome screen.
    case signedOut
    /// Showing a QR code for the phone to scan (nil while the first one comes).
    case scanning(code: String?)
    /// Google sign-in finished; the phone is being asked to confirm.
    case pairing(emoji: String?)
    /// Paired, getting the first answer from the phone.
    case connecting
    case ready
}

public struct ChatThread: Sendable {
    public var messages: [Message] = []
    public var cursor: String?
    public var hasMore = true
    public var loading = false
    public var loadedOnce = false
    /// Set when the last first-page load failed, so the pane can offer a retry
    /// instead of spinning forever.
    public var loadFailed = false
}

/// A file waiting to go out with the next message.
public struct OutgoingAttachment: Identifiable, Hashable, Sendable {
    public var id = UUID()
    public var name: String
    public var mime: String
    public var data: Data

    public init(name: String, mime: String, data: Data) {
        self.name = name
        self.mime = mime
        self.data = data
    }

    public var isImage: Bool { mime.hasPrefix("image/") }
}

/// The whole app's state and every action it can take. It owns the helper
/// process and the Keychain item; views only read it and call its methods.
@MainActor
@Observable
public final class RelayModel {
    // MARK: Published state

    public private(set) var phase: Phase = .launching
    public private(set) var connectionState = "disconnected"
    public private(set) var phoneResponding = true
    /// Another browser took over Messages for web; this one is idle until "Use here".
    public private(set) var otherSessionActive = false
    /// Google rejected the saved sign-in. The pairing is intact; signing in again fixes it.
    public private(set) var needsGoogleSignIn = false
    public private(set) var pairingError: String?
    /// True after a Google pairing failed in a way a retry with the same
    /// sign-in can fix (the phone timed out, the wrong emoji was tapped).
    /// Otherwise (wrong account, sign-in rejected) the sign-in should be dropped.
    public private(set) var retryKeepsSignIn = false
    /// The Google account the current sign-in belongs to, when Google said.
    public private(set) var signedInAs: String?
    /// The account of the last successful pairing, sealed in the Keychain, so a
    /// later sign-in can skip typing the email.
    public private(set) var rememberedAccount: String?
    /// A Chrome sign-in Relay is waiting for, with its one-time key.
    public private(set) var browserHandoff: BrowserHandoff?

    nonisolated static func retryKeepsSignIn(code: String?) -> Bool {
        ["incorrect_emoji", "pairing_cancelled", "pairing_timeout", "phone_not_responding"].contains(code ?? "")
    }
    public private(set) var lastError: String?

    public private(set) var conversations: [String: Conversation] = [:]
    public private(set) var threads: [String: ChatThread] = [:]
    public private(set) var typing: [String: Set<String>] = [:]
    public private(set) var avatars: [String: Data] = [:]
    public private(set) var settings = PhoneSettings()
    public private(set) var contacts: [Contact] = []
    public private(set) var topContacts: [Contact] = []
    public private(set) var loadedFolders: Set<Folder> = []
    public private(set) var folderLoading: Set<Folder> = []

    public var selectedConversationID: String? {
        didSet {
            if let id = selectedConversationID, id != oldValue {
                openConversation(id)
            }
        }
    }
    public var folder: Folder = .inbox {
        didSet { if folder != oldValue { loadFolder(folder) } }
    }
    public var searchText = ""
    public var drafts: [String: String] = [:]
    public var replyTargets: [String: Message] = [:]
    public var pendingAttachments: [String: [OutgoingAttachment]] = [:]
    /// Whether the window is in front; read receipts and notifications depend on it.
    public var appIsActive = true {
        didSet { if appIsActive { markSelectedReadIfNeeded() } }
    }
    /// Relay is behind its lock. Nothing is marked read and nothing is acted on
    /// while it is, whatever window is in front.
    public var isLocked = false {
        didSet { if !isLocked { markSelectedReadIfNeeded() } }
    }
    /// The user is looking at this conversation right now.
    public func isViewing(_ conversationID: String?) -> Bool {
        appIsActive && !isLocked && conversationID != nil && selectedConversationID == conversationID
    }
    /// One send carries at most this much in attachments, so its line to the
    /// helper stays well inside the helper's frame limit.
    public static let maxAttachmentBytes = 95 * 1024 * 1024

    /// The helper's log, most recent last, in memory only.
    public private(set) var log: [String] = []

    // MARK: Hooks the app layer sets

    /// A new incoming message arrived that the user isn't looking at.
    public var onIncomingMessage: ((Conversation, Message) -> Void)?

    // MARK: Private

    private let store: SessionStore
    private let mutedStore: SessionStore
    private let accountStore: SessionStore
    private let makeTransport: () throws -> LineTransport
    private var connection: HelperConnection?
    private var eventTask: Task<Void, Never>?
    private var restartAttempts = 0
    /// Bumped by every launch, so a relaunch scheduled for an older helper
    /// can't replace a newer one.
    private var helperGeneration = 0
    /// Counts QR attempts, so a late check on an old one does nothing.
    private var qrAttempt = 0
    /// How long Relay waits for the first code before deciding the helper is
    /// stuck. Longer than the helper's own request timeouts, so a real network
    /// failure reports itself first.
    var qrDeadline: Duration = .seconds(35)
    private var launchedAt = Date()
    private var seenMessageIDs = Set<String>()
    /// Participants whose picture was asked for (answered or not), and those
    /// still waiting to be asked.
    private var avatarRequested = Set<String>()
    private var avatarQueue: [String] = []
    private var avatarFlushScheduled = false
    private var folderCursors: [Folder: String] = [:]
    private var typingTimers: [String: Task<Void, Never>] = [:]
    private var localPreviews: [String: Data] = [:]
    private let media = MediaCache()
    private var lastTypingSent: [String: Date] = [:]
    private var stopping = false

    public init(store: SessionStore, mutedStore: SessionStore = MemorySessionStore(),
                accountStore: SessionStore = MemorySessionStore(),
                makeTransport: @escaping () throws -> LineTransport) {
        self.store = store
        self.mutedStore = mutedStore
        self.accountStore = accountStore
        self.makeTransport = makeTransport
        mutedIDs = loadMuted()
        rememberedAccount = (try? accountStore.load()).flatMap { $0 }.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Keeps the account for next time, only where it can be sealed.
    private func rememberAccount(_ account: String?) {
        guard let account, !account.isEmpty else { return }
        rememberedAccount = account
        if accountStore.persists { try? accountStore.save(account) }
    }

    // MARK: - Lifecycle

    public func start() {
        stopping = false
        launchedAt = Date()
        launchHelper()
    }

    public func stop() async {
        stopping = true
        eventTask?.cancel()
        await connection?.close()
        connection = nil
    }

    @discardableResult
    private func launchHelper() -> Task<Bool, Never>? {
        helperGeneration += 1
        let session: String?
        do {
            session = try store.load()
        } catch {
            lastError = error.localizedDescription
            session = nil
        }
        let connection: HelperConnection
        do {
            connection = HelperConnection(transport: try makeTransport())
        } catch {
            lastError = "Relay couldn't start its connection engine: \(error.localizedDescription)"
            phase = .signedOut
            return nil
        }
        self.connection = connection
        eventTask?.cancel()
        eventTask = Task { [weak self] in
            await connection.run()
            for await event in connection.events {
                self?.handle(event)
            }
            // A connection replaced on purpose ends quietly.
            if !Task.isCancelled { self?.helperEnded() }
        }
        return Task {
            do {
                struct Start: Encodable { var session: String?; var debug: Bool }
                struct Started: Decodable { var state: String }
                let started = try await connection.request("start", params: Start(session: session, debug: false), as: Started.self)
                // A fresh helper started mid-QR keeps the QR screen up.
                if case .scanning = phase, started.state == "unpaired" {} else {
                    phase = started.state == "unpaired" ? .signedOut : .connecting
                }
                restartAttempts = 0
                return true
            } catch {
                lastError = error.localizedDescription
                phase = session == nil ? .signedOut : .connecting
                return false
            }
        }
    }

    private func helperEnded() {
        guard !stopping else { return }
        connection = nil
        connectionState = "disconnected"
        restartAttempts += 1
        guard restartAttempts <= 5 else {
            lastError = "Relay's connection engine keeps stopping. Quit and reopen Relay."
            return
        }
        let delay = Double(1 << min(restartAttempts, 5))
        let generation = helperGeneration
        Task {
            try? await Task.sleep(for: .seconds(delay))
            if !stopping, generation == helperGeneration { launchHelper() }
        }
    }

    // MARK: - Events

    private func handle(_ event: HelperEvent) {
        switch event.name {
        case "session":
            struct Payload: Decodable { var session: String? }
            guard let payload = try? event.decode(Payload.self) else { return }
            do {
                if let session = payload.session {
                    try store.save(session)
                } else {
                    try store.delete()
                }
            } catch {
                lastError = error.localizedDescription
            }

        case "connection":
            guard let payload = try? event.decode(ConnectionEvent.self) else { return }
            connectionState = payload.state
            if payload.state == "connected", phase == .connecting || phase == .launching {
                // Wait for `ready`, but don't leave the user staring at a spinner
                // if the phone is slow to send it.
                Task {
                    try? await Task.sleep(for: .seconds(8))
                    if phase == .connecting { becomeReady() }
                }
            }

        case "ready":
            becomeReady()

        case "phone":
            struct Payload: Decodable { var responding: Bool }
            if let payload = try? event.decode(Payload.self) { phoneResponding = payload.responding }

        case "alert":
            guard let alert = try? event.decode(AlertEvent.self) else { return }
            if alert.kind == "browser_inactive" { otherSessionActive = true }
            if alert.kind == "browser_active" { otherSessionActive = false }

        case "logged_out":
            try? store.delete()
            resetAccountState()
            phase = .signedOut
            lastError = "This pairing has ended. Pair again to reconnect."

        case "auth_expired":
            needsGoogleSignIn = true

        case "pair.emoji":
            struct Payload: Decodable { var emoji: String }
            if let payload = try? event.decode(Payload.self) {
                pairingError = nil
                phase = .pairing(emoji: payload.emoji)
            }

        case "pair.qr":
            struct Payload: Decodable { var url: String }
            if let payload = try? event.decode(Payload.self), case .scanning = phase {
                phase = .scanning(code: payload.url)
            }

        case "pair.done":
            pairingError = nil
            rememberAccount(signedInAs)
            phase = .connecting

        case "pair.failed":
            struct Payload: Decodable { var code: String; var message: String }
            let payload = try? event.decode(Payload.self)
            if case .scanning = phase {
                // The helper's own words fit the QR flow better than the emoji ones.
                pairingError = payload?.message ?? "Pairing didn't finish. Try again."
            } else {
                pairingError = Self.pairingMessage(code: payload?.code, fallback: payload?.message)
                retryKeepsSignIn = Self.retryKeepsSignIn(code: payload?.code)
                signedInAs = nil
            }
            phase = .signedOut

        case "conversation":
            guard let conversation = try? event.decode(Conversation.self) else { return }
            upsert(conversation)

        case "message":
            guard let message = try? event.decode(Message.self) else { return }
            receive(message)

        case "typing":
            guard let payload = try? event.decode(TypingEvent.self) else { return }
            setTyping(payload)

        case "settings":
            if let payload = try? event.decode(PhoneSettings.self) { settings = payload }

        default:
            break
        }
    }

    private func becomeReady() {
        guard phase != .ready else { return }
        phase = .ready
        needsGoogleSignIn = false
        loadedFolders.removeAll()
        loadFolder(.inbox)
        if folder != .inbox { loadFolder(folder) }
        Task { await loadContacts() }
        if let selectedConversationID { openConversation(selectedConversationID, force: true) }
    }

    static func pairingMessage(code: String?, fallback: String?) -> String {
        switch code {
        case "incorrect_emoji": "The emoji you tapped on your phone didn't match. Try again."
        case "pairing_cancelled": "Pairing was cancelled on your phone."
        case "pairing_timeout": "Your phone didn't confirm in time. Try again with the phone unlocked."
        case "no_phone_found": "No phone with Google Messages is signed in to that Google account."
        case "auth_expired": "Google didn't accept that sign-in. Try again."
        default: fallback ?? "Pairing didn't finish. Try again."
        }
    }

    // MARK: - Sign-in and pairing

    /// Google sign-in finished in the app's private web view; hand the cookies
    /// to the helper and start the emoji confirmation.
    public func pair(cookies: [String: String], account: String? = nil) async {
        pairingError = nil
        retryKeepsSignIn = false
        signedInAs = account
        phase = .pairing(emoji: nil)
        struct Params: Encodable { var cookies: [String: String] }
        do {
            try await helper().call("pair.google", params: Params(cookies: cookies), timeout: .seconds(30))
        } catch {
            let code = (error as? HelperError)?.code
            pairingError = Self.pairingMessage(code: code, fallback: error.localizedDescription)
            retryKeepsSignIn = Self.retryKeepsSignIn(code: code)
            phase = .signedOut
        }
    }

    /// Starts a sign-in in Chrome, where passkeys work: returns the address to
    /// open there. Relay then waits for `relay://pair` from its extension.
    public func startBrowserSignIn() -> URL {
        if let handoff = browserHandoff, !handoff.isExpired { return handoff.startURL }
        pairingError = nil
        let handoff = BrowserHandoff()
        browserHandoff = handoff
        return handoff.startURL
    }

    public func cancelBrowserSignIn() {
        browserHandoff = nil
        pairingError = nil
    }

    /// The extension's `relay://pair` link. Anything not sealed to the waiting
    /// handoff is refused; with nothing waiting, the link is ignored. Returns
    /// whether it was a real sign-in, so only that brings Relay forward.
    @discardableResult
    public func receiveBrowserSignIn(_ url: URL) async -> Bool {
        guard let handoff = browserHandoff else { return false }
        guard !handoff.isExpired else {
            browserHandoff = nil
            pairingError = "That Chrome sign-in waited too long. Start it again."
            return false
        }
        do {
            let contents = try handoff.open(url)
            browserHandoff = nil
            await pair(cookies: contents.cookies, account: contents.account)
            return true
        } catch {
            pairingError = "Relay couldn't read what Chrome sent. Check the code in Chrome matches, then send it again."
            return false
        }
    }

    /// QR-code pairing: no Google sign-in. The phone scans the code Relay shows,
    /// and Relay keeps only the pairing with the phone, never Google's login.
    public func pairWithQR() async {
        await pairWithQR(retry: true)
    }

    private func pairWithQR(retry: Bool) async {
        browserHandoff = nil
        signedInAs = nil
        pairingError = nil
        retryKeepsSignIn = false
        lastError = nil
        phase = .scanning(code: nil)
        qrAttempt += 1
        let attempt = qrAttempt
        do {
            try await helper().call("pair.qr")
        } catch {
            pairingError = error.localizedDescription
            phase = .signedOut
            return
        }
        // A helper that accepted the request but never sends a code is stuck:
        // the spinner would turn forever. Start a fresh helper and ask once more.
        try? await Task.sleep(for: qrDeadline)
        guard attempt == qrAttempt, case .scanning(code: nil) = phase else { return }
        let started = await restartHelper()
        guard attempt == qrAttempt else { return }
        guard started else {
            // The fresh helper didn't start; its own error says why.
            pairingError = lastError ?? "Relay's connection engine didn't start. Try again."
            phase = .signedOut
            return
        }
        if retry {
            await pairWithQR(retry: false)
        } else {
            pairingError = "Google didn't send a pairing code. Check that this Mac is online, then try again."
            phase = .signedOut
        }
    }

    /// Replaces the helper with a fresh one and waits until it has started.
    private func restartHelper() async -> Bool {
        eventTask?.cancel()
        eventTask = nil
        await connection?.close()
        connection = nil
        return await launchHelper()?.value ?? false
    }

    public func cancelPairing() async {
        qrAttempt += 1
        signedInAs = nil
        try? await connection?.call("pair.cancel")
        phase = .signedOut
    }

    /// Google sign-in again after `auth_expired`: the pairing survives.
    public func refreshGoogleSignIn(cookies: [String: String], account: String? = nil) async {
        struct Params: Encodable { var cookies: [String: String] }
        do {
            try await helper().call("cookies.update", params: Params(cookies: cookies))
            needsGoogleSignIn = false
            // A fresh sign-in for the same pairing: only fill in a missing account,
            // never replace it with whichever account Google happened to return.
            if rememberedAccount == nil { rememberAccount(account) }
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Ends the pairing on the phone and wipes everything this Mac kept.
    public func signOut() async {
        var phoneTold = true
        do {
            try await helper().call("unpair", timeout: .seconds(15))
        } catch {
            phoneTold = false
        }
        try? store.delete()
        try? mutedStore.delete()
        try? accountStore.delete()
        rememberedAccount = nil
        signedInAs = nil
        mutedIDs.removeAll()
        resetAccountState()
        phase = .signedOut
        if !phoneTold {
            lastError = "Signed out on this Mac, but your phone couldn't be told. In Google Messages on your phone, open Device pairing and remove this computer."
        }
    }

    public func useHere() async {
        do {
            try await helper().call("session.takeover")
            otherSessionActive = false
        } catch {
            lastError = error.localizedDescription
        }
    }

    private func resetAccountState() {
        conversations.removeAll()
        threads.removeAll()
        typing.removeAll()
        avatars.removeAll()
        avatarRequested.removeAll()
        avatarQueue.removeAll()
        folderCursors.removeAll()
        contacts.removeAll()
        topContacts.removeAll()
        drafts.removeAll()
        replyTargets.removeAll()
        pendingAttachments.removeAll()
        localPreviews.removeAll()
        loadedFolders.removeAll()
        selectedConversationID = nil
        media.removeAll()
        needsGoogleSignIn = false
        otherSessionActive = false
    }

    // MARK: - Conversations

    /// The sidebar's list for the current folder and search, newest first,
    /// pinned conversations on top.
    public var visibleConversations: [Conversation] {
        let query = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        return conversations.values
            .filter { $0.folder == folder && !$0.deleted }
            .filter { query.isEmpty || matches($0, query: query) }
            .sorted { a, b in
                if a.pinned != b.pinned { return a.pinned }
                return a.timestamp > b.timestamp
            }
    }

    /// Loaded messages that match the search, for the "Messages" section of results.
    public var messageSearchResults: [(Conversation, Message)] {
        let query = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        guard query.count >= 2 else { return [] }
        var results: [(Conversation, Message)] = []
        for (id, thread) in threads {
            guard let conversation = conversations[id], conversation.folder == folder else { continue }
            for message in thread.messages.reversed() where message.text.lowercased().contains(query) {
                results.append((conversation, message))
                if results.count >= 50 { break }
            }
        }
        return results.sorted { $0.1.timestamp > $1.1.timestamp }
    }

    private func matches(_ conversation: Conversation, query: String) -> Bool {
        if conversation.displayName.lowercased().contains(query) { return true }
        let digits = query.filter(\.isNumber)
        for participant in conversation.participants {
            if participant.name.lowercased().contains(query) { return true }
            if !digits.isEmpty && participant.number.filter(\.isNumber).contains(digits) { return true }
        }
        return conversation.latestMessage?.text.lowercased().contains(query) ?? false
    }

    /// Whether the phone has older conversations in this folder than are loaded.
    public func hasMoreConversations(_ folder: Folder) -> Bool {
        folderCursors[folder] != nil
    }

    public var unreadCount: Int {
        conversations.values.filter { $0.folder == .inbox && $0.unread && !$0.muted }.count
    }

    public var selectedConversation: Conversation? {
        selectedConversationID.flatMap { conversations[$0] }
    }

    public func loadFolder(_ folder: Folder, more: Bool = false) {
        guard phase == .ready, !folderLoading.contains(folder) else { return }
        if more && folderCursors[folder] == nil { return }
        folderLoading.insert(folder)
        Task {
            defer { folderLoading.remove(folder) }
            struct Params: Encodable { var folder: String; var count: Int; var cursor: String? }
            struct Result: Decodable { var conversations: [Conversation]; var cursor: String? }
            do {
                guard let connection else { return }
                let result = try await connection.request(
                    "conversations.list",
                    params: Params(folder: folder.rawValue, count: 100, cursor: more ? folderCursors[folder] : nil),
                    as: Result.self)
                for conversation in result.conversations { upsert(conversation) }
                if more || !loadedFolders.contains(folder) {
                    folderCursors[folder] = result.conversations.isEmpty ? nil : result.cursor
                }
                loadedFolders.insert(folder)
            } catch {
                lastError = error.localizedDescription
            }
        }
    }

    /// Google Messages for web has no mute, so muting is this Mac's own setting:
    /// a muted conversation never notifies or counts toward the Dock badge here.
    /// Only conversation IDs are stored.
    /// Kept sealed in the Keychain beside the session, not in preferences.
    public private(set) var mutedIDs: Set<String> = []

    public func setMuted(_ conversationID: String, _ muted: Bool) {
        if muted { mutedIDs.insert(conversationID) } else { mutedIDs.remove(conversationID) }
        if let data = try? JSONEncoder().encode(Array(mutedIDs).sorted()) {
            do {
                try mutedStore.save(String(decoding: data, as: UTF8.self))
            } catch {
                lastError = error.localizedDescription
            }
        }
        conversations[conversationID]?.muted = muted
    }

    private func loadMuted() -> Set<String> {
        // Older builds kept the list in preferences; move it into the Keychain,
        // and only drop the old copy once the sealed one is saved. A store that
        // doesn't persist (the demo's) never takes it.
        if mutedStore.persists, let legacy = UserDefaults.standard.stringArray(forKey: "mutedConversations") {
            if let data = try? JSONEncoder().encode(legacy),
               (try? mutedStore.save(String(decoding: data, as: UTF8.self))) != nil {
                UserDefaults.standard.removeObject(forKey: "mutedConversations")
            }
            return Set(legacy)
        }
        guard let text = try? mutedStore.load(),
              let list = try? JSONDecoder().decode([String].self, from: Data(text.utf8)) else { return [] }
        return Set(list)
    }

    private func upsert(_ conversation: Conversation) {
        var conversation = conversation
        conversation.muted = mutedIDs.contains(conversation.id)
        conversations[conversation.id] = conversation
        for participant in conversation.participants where !participant.isMe {
            requestAvatar(participant.id)
        }
        if conversation.id == selectedConversationID { markSelectedReadIfNeeded() }
    }

    public func update(_ conversationID: String, action: String, name: String? = nil) async {
        if action == "mute" || action == "unmute" {
            setMuted(conversationID, action == "mute")
            return
        }
        struct Params: Encodable { var conversationID: String; var action: String; var name: String? }
        do {
            try await helper().call("conversation.update", params: Params(conversationID: conversationID, action: action, name: name))
            if var conversation = conversations[conversationID] {
                switch action {
                case "archive": conversation.folder = .archive
                case "unarchive": conversation.folder = .inbox
                case "mute": conversation.muted = true
                case "unmute": conversation.muted = false
                case "spam", "block": conversation.folder = .spamBlocked
                case "unblock": conversation.folder = .inbox
                case "rename": conversation.name = name ?? conversation.name
                case "delete":
                    conversations.removeValue(forKey: conversationID)
                    threads.removeValue(forKey: conversationID)
                    if selectedConversationID == conversationID { selectedConversationID = nil }
                    return
                default: break
                }
                conversations[conversationID] = conversation
                if conversation.folder != folder, selectedConversationID == conversationID {
                    selectedConversationID = nil
                }
            }
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Opens (or creates) the conversation with these numbers and selects it.
    public func startConversation(numbers: [String], groupName: String?) async -> Bool {
        struct Params: Encodable { var numbers: [String]; var groupName: String?; var rcsGroup: Bool }
        struct Result: Decodable { var conversation: Conversation }
        do {
            guard let connection else { return false }
            let result = try await connection.request(
                "conversation.start",
                params: Params(numbers: numbers, groupName: groupName, rcsGroup: numbers.count > 1 && settings.rcsEnabled),
                as: Result.self)
            upsert(result.conversation)
            folder = result.conversation.folder
            selectedConversationID = result.conversation.id
            return true
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    public func loadContacts() async {
        struct Result: Decodable { var contacts: [Contact] }
        guard let connection else { return }
        if let top = try? await connection.request("contacts.top", as: Result.self) {
            topContacts = top.contacts
        }
        if let all = try? await connection.request("contacts.list", as: Result.self, timeout: .seconds(90)) {
            contacts = all.contacts.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }
    }

    // MARK: - Messages

    public func thread(_ conversationID: String) -> ChatThread {
        threads[conversationID] ?? ChatThread()
    }

    private func openConversation(_ id: String, force: Bool = false) {
        if force || !(threads[id]?.loadedOnce ?? false) {
            loadMessages(id, older: false)
        }
        markSelectedReadIfNeeded()
    }

    public func retryLoad(_ conversationID: String) {
        loadMessages(conversationID, older: false)
    }

    public func loadOlderMessages(_ conversationID: String) {
        loadMessages(conversationID, older: true)
    }

    private func loadMessages(_ conversationID: String, older: Bool) {
        var thread = threads[conversationID] ?? ChatThread()
        guard phase == .ready, !thread.loading else { return }
        if older && (!thread.hasMore || thread.cursor == nil) { return }
        thread.loading = true
        thread.loadFailed = false
        threads[conversationID] = thread
        Task {
            struct Params: Encodable { var conversationID: String; var count: Int; var cursor: String? }
            struct Result: Decodable { var messages: [Message]; var cursor: String? }
            do {
                guard let connection else { throw HelperError.helperExited }
                let result = try await connection.request(
                    "messages.list",
                    params: Params(conversationID: conversationID, count: older ? 50 : 40, cursor: older ? thread.cursor : nil),
                    as: Result.self)
                var updated = threads[conversationID] ?? ChatThread()
                for message in result.messages { seenMessageIDs.insert(message.id) }
                updated.messages = Self.merge(updated.messages, result.messages)
                if older || !updated.loadedOnce {
                    updated.cursor = result.cursor
                    updated.hasMore = result.cursor != nil && !result.messages.isEmpty
                }
                updated.loading = false
                updated.loadedOnce = true
                threads[conversationID] = updated
                markSelectedReadIfNeeded()
            } catch {
                threads[conversationID]?.loading = false
                if !older { threads[conversationID]?.loadFailed = true }
                lastError = error.localizedDescription
            }
        }
    }

    /// Merges by id, replacing pending local copies matched by tmpID, oldest first.
    static func merge(_ existing: [Message], _ incoming: [Message]) -> [Message] {
        var byID: [String: Message] = [:]
        var order: [String] = []
        for message in existing {
            if byID[message.id] == nil { order.append(message.id) }
            byID[message.id] = message
        }
        for message in incoming {
            if let tmpID = message.tmpID, tmpID != message.id, byID[tmpID] != nil {
                byID.removeValue(forKey: tmpID)
                order.removeAll { $0 == tmpID }
            }
            if byID[message.id] == nil { order.append(message.id) }
            byID[message.id] = message
        }
        return order.compactMap { byID[$0] }.sorted {
            if $0.timestamp != $1.timestamp { return $0.timestamp < $1.timestamp }
            return $0.id < $1.id
        }
    }

    private func receive(_ message: Message) {
        // The phone confirmed a send: the local copies of its attachments can go.
        if let tmpID = message.tmpID, tmpID != message.id,
           let pending = threads[message.conversationID]?.messages.first(where: { $0.id == tmpID }) {
            for part in pending.media { localPreviews[part.id] = nil }
        }
        let isNew = !seenMessageIDs.contains(message.id) && !(message.tmpID.map { seenMessageIDs.contains($0) } ?? false)
        seenMessageIDs.insert(message.id)
        if threads[message.conversationID] != nil {
            threads[message.conversationID]?.messages = Self.merge(threads[message.conversationID]?.messages ?? [], [message])
        }
        // A message from them ends their typing bubble.
        if !message.fromMe { typing[message.conversationID]?.remove(message.participantID) }

        if var conversation = conversations[message.conversationID], message.timestamp >= conversation.timestamp, !message.isSystem {
            conversation.timestamp = message.timestamp
            conversation.latestMessage = LatestMessage(
                id: message.id, text: message.text, fromMe: message.fromMe, timestamp: message.timestamp,
                status: message.status, hasMedia: !message.media.isEmpty,
                senderName: conversation.participant(message.participantID)?.shortName)
            if !message.fromMe && !isViewing(message.conversationID) {
                conversation.unread = true
            }
            conversations[message.conversationID] = conversation
        }

        let recent = message.date > launchedAt.addingTimeInterval(-60)
        let viewing = isViewing(message.conversationID)
        if isNew && recent && !message.fromMe && !message.isSystem && !viewing,
           let conversation = conversations[message.conversationID], !conversation.muted {
            onIncomingMessage?(conversation, message)
        }
        if viewing { markSelectedReadIfNeeded() }
    }

    private func markSelectedReadIfNeeded() {
        guard isViewing(selectedConversationID), phase == .ready, let id = selectedConversationID,
              var conversation = conversations[id], conversation.unread else { return }
        let messageID = threads[id]?.messages.last(where: { !$0.fromMe })?.id ?? conversation.latestMessage?.id
        guard let messageID else { return }
        conversation.unread = false
        conversation.unreadCount = 0
        conversations[id] = conversation
        Task {
            struct Params: Encodable { var conversationID: String; var messageID: String }
            try? await connection?.call("message.markRead", params: Params(conversationID: id, messageID: messageID))
        }
    }

    public func markUnread(_ conversationID: String) {
        conversations[conversationID]?.unread = true
    }

    public func send(in conversationID: String) {
        let text = (drafts[conversationID] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let attachments = pendingAttachments[conversationID] ?? []
        guard !text.isEmpty || !attachments.isEmpty else { return }
        let total = attachments.reduce(0) { $0 + $1.data.count }
        guard total <= Self.maxAttachmentBytes else {
            lastError = "Those attachments add up to \(RelayFormat.byteCount(Int64(total))). One message can carry up to \(RelayFormat.byteCount(Int64(Self.maxAttachmentBytes)))."
            return
        }
        let reply = replyTargets[conversationID]
        drafts[conversationID] = ""
        pendingAttachments[conversationID] = []
        replyTargets[conversationID] = nil
        setTypingState(conversationID, typing: false)
        deliver(text: text, attachments: attachments, replyToID: reply?.id, in: conversationID)
    }

    /// Sends again a message that failed, as a new message.
    public func retry(_ message: Message) {
        guard message.status == .failed else { return }
        threads[message.conversationID]?.messages.removeAll { $0.id == message.id }
        let attachments: [OutgoingAttachment] = message.media.compactMap { part in
            localPreviews[part.id].map { OutgoingAttachment(name: part.name, mime: part.mime, data: $0) }
        }
        deliver(text: message.text, attachments: attachments, replyToID: message.replyToID, in: message.conversationID)
    }

    private func deliver(text: String, attachments: [OutgoingAttachment], replyToID: String?, in conversationID: String) {
        let tmpID = "tmp_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let localMedia = attachments.map { attachment -> Media in
            let partID = "local_" + attachment.id.uuidString
            localPreviews[partID] = attachment.data
            return Media(id: partID, mediaID: "", key: "", mime: attachment.mime, name: attachment.name,
                         size: Int64(attachment.data.count))
        }
        let pending = Message(
            id: tmpID, tmpID: tmpID, conversationID: conversationID,
            participantID: conversations[conversationID]?.selfParticipantID ?? "",
            fromMe: true, timestamp: Int64(Date().timeIntervalSince1970 * 1000),
            status: .sending, text: text, media: localMedia, replyToID: replyToID,
            isRCS: conversations[conversationID]?.isRCS ?? false)
        seenMessageIDs.insert(tmpID)
        var thread = threads[conversationID] ?? ChatThread()
        thread.messages = Self.merge(thread.messages, [pending])
        threads[conversationID] = thread

        Task {
            struct Attachment: Encodable { var data: String; var mime: String; var name: String }
            struct Params: Encodable {
                var conversationID: String
                var tmpID: String
                var text: String
                var replyToID: String?
                var attachments: [Attachment]
                var forceSMS: Bool
            }
            let params = Params(
                conversationID: conversationID, tmpID: tmpID, text: text, replyToID: replyToID,
                attachments: attachments.map { Attachment(data: $0.data.base64EncodedString(), mime: $0.mime, name: $0.name) },
                forceSMS: false)
            do {
                guard let connection else { throw HelperError.helperExited }
                try await connection.call("message.send", params: params, timeout: .seconds(attachments.isEmpty ? 60 : 300))
            } catch {
                markFailed(tmpID: tmpID, in: conversationID, detail: error.localizedDescription)
            }
        }
    }

    private func markFailed(tmpID: String, in conversationID: String, detail: String) {
        guard let index = threads[conversationID]?.messages.firstIndex(where: { $0.id == tmpID }),
              threads[conversationID]?.messages[index].status == .sending else {
            // Part of the send already went through and replaced the placeholder;
            // what failed after it still has to be said.
            lastError = "Part of your message didn't send: \(detail)"
            return
        }
        threads[conversationID]?.messages[index].status = .failed
        threads[conversationID]?.messages[index].statusDetail = detail
    }

    public func react(_ emoji: String, to message: Message) {
        let existing = message.reactions.first { $0.mine }
        let action: String
        if existing?.emoji == emoji { action = "remove" } else if existing != nil { action = "switch" } else { action = "add" }
        Task {
            struct Params: Encodable { var messageID: String; var emoji: String; var action: String }
            do {
                try await helper().call("message.react", params: Params(messageID: message.id, emoji: emoji, action: action))
            } catch {
                lastError = error.localizedDescription
            }
        }
    }

    public func delete(_ message: Message) {
        threads[message.conversationID]?.messages.removeAll { $0.id == message.id }
        guard !message.id.hasPrefix("tmp_") else { return }
        Task {
            struct Params: Encodable { var messageID: String }
            do {
                try await helper().call("message.delete", params: Params(messageID: message.id))
            } catch {
                lastError = error.localizedDescription
            }
        }
    }

    public func message(_ id: String, in conversationID: String) -> Message? {
        threads[conversationID]?.messages.first { $0.id == id }
    }

    // MARK: - Typing

    /// Called as the user types; tells the phone at most every 3 seconds.
    public func userTyped(in conversationID: String) {
        let text = drafts[conversationID] ?? ""
        if text.isEmpty {
            setTypingState(conversationID, typing: false)
            return
        }
        let last = lastTypingSent[conversationID] ?? .distantPast
        if Date().timeIntervalSince(last) > 3 {
            setTypingState(conversationID, typing: true)
        }
    }

    private func setTypingState(_ conversationID: String, typing: Bool) {
        guard phase == .ready, conversations[conversationID]?.isRCS == true else { return }
        lastTypingSent[conversationID] = typing ? Date() : .distantPast
        Task {
            struct Params: Encodable { var conversationID: String; var typing: Bool }
            try? await connection?.call("typing.set", params: Params(conversationID: conversationID, typing: typing))
        }
    }

    private func setTyping(_ event: TypingEvent) {
        let who = event.participantID ?? "someone"
        let key = event.conversationID + "|" + who
        typingTimers[key]?.cancel()
        if event.typing {
            typing[event.conversationID, default: []].insert(who)
            typingTimers[key] = Task { [weak self] in
                try? await Task.sleep(for: .seconds(15))
                guard !Task.isCancelled else { return }
                self?.typing[event.conversationID]?.remove(who)
            }
        } else {
            typing[event.conversationID]?.remove(who)
        }
    }

    public func isTyping(_ conversationID: String) -> Bool {
        !(typing[conversationID]?.isEmpty ?? true)
    }

    // MARK: - Media and avatars

    public func requestAvatar(_ participantID: String) {
        guard !participantID.isEmpty, avatars[participantID] == nil, !avatarRequested.contains(participantID) else { return }
        avatarRequested.insert(participantID)
        avatarQueue.append(participantID)
        guard !avatarFlushScheduled else { return }
        avatarFlushScheduled = true
        // One flush for the burst that follows a conversation list.
        Task {
            try? await Task.sleep(for: .milliseconds(150))
            await flushAvatarRequests()
            avatarFlushScheduled = false
        }
    }

    /// Asks for every queued picture, fifty at a time, one batch after another.
    /// A participant with no picture is asked once per sign-in, not again.
    private func flushAvatarRequests() async {
        struct Params: Encodable { var participantIDs: [String] }
        struct Result: Decodable { var avatars: [String: String] }
        while !avatarQueue.isEmpty {
            guard let connection else {
                // No helper right now: forget the queue so a later sighting asks again.
                for id in avatarQueue { avatarRequested.remove(id) }
                avatarQueue.removeAll()
                return
            }
            let batch = Array(avatarQueue.prefix(50))
            avatarQueue.removeFirst(batch.count)
            guard let result = try? await connection.request("avatars.get", params: Params(participantIDs: batch), as: Result.self) else {
                // Let a later sighting ask again.
                for id in batch { avatarRequested.remove(id) }
                continue
            }
            for (id, base64) in result.avatars {
                if let data = Data(base64Encoded: base64), !data.isEmpty { avatars[id] = data }
            }
        }
    }

    /// The bytes for a media part: a local preview for a message still sending,
    /// the in-memory cache, or a download from the phone.
    public func mediaData(_ part: Media, thumbnail: Bool = false) async -> Data? {
        if let local = localPreviews[part.id] { return local }
        if let inline = part.inlineData, let data = Data(base64Encoded: inline) { return data }
        let mediaID = thumbnail ? (part.thumbnailMediaID ?? part.mediaID) : part.mediaID
        let key = thumbnail ? (part.thumbnailKey ?? part.key) : part.key
        guard !mediaID.isEmpty, !key.isEmpty, let connection else { return nil }
        return await media.data(for: mediaID) {
            struct Params: Encodable { var mediaID: String; var key: String; var mime: String }
            struct Result: Decodable { var data: String }
            let result = try await connection.request("media.download", params: Params(mediaID: mediaID, key: key, mime: part.mime),
                                                      as: Result.self, timeout: .seconds(180))
            return Data(base64Encoded: result.data)
        }
    }

    /// Asks the phone for the full-size copy of a part that arrived as a
    /// thumbnail only; the updated message arrives as a `message` event.
    public func requestFullSize(_ part: Media, of message: Message) {
        Task {
            struct Params: Encodable { var messageID: String; var actionMessageID: String }
            do {
                try await helper().call("media.fullSize", params: Params(messageID: message.id, actionMessageID: part.id))
            } catch {
                lastError = error.localizedDescription
            }
        }
    }

    /// The live helper, or the error a missing one means; never a silent no-op.
    private func helper() throws -> HelperConnection {
        guard let connection else { throw HelperError.helperExited }
        return connection
    }

    // MARK: - Diagnostics

    public func appendLog(_ line: String) {
        log.append(line)
        if log.count > 500 { log.removeFirst(log.count - 500) }
    }

    public func dismissError() {
        lastError = nil
    }

    // MARK: - Previews

    /// Fills the model with sample data for SwiftUI previews and screenshots.
    public func loadSample(_ conversations: [Conversation], threads: [String: [Message]], selected: String?) {
        phase = .ready
        connectionState = "connected"
        for conversation in conversations { self.conversations[conversation.id] = conversation }
        for conversation in conversations {
            self.threads[conversation.id] = ChatThread(messages: [], cursor: nil, hasMore: false, loading: false, loadedOnce: true)
        }
        for (id, messages) in threads {
            self.threads[id] = ChatThread(messages: messages, cursor: nil, hasMore: false, loading: false, loadedOnce: true)
        }
        loadedFolders = [.inbox]
        selectedConversationIDWithoutLoading(selected)
    }

    public func setPhaseForPreview(_ phase: Phase, error: String? = nil) {
        self.phase = phase
        self.pairingError = error
    }

    public func setTypingForPreview(_ conversationID: String) {
        typing[conversationID] = ["preview"]
    }

    private func selectedConversationIDWithoutLoading(_ id: String?) {
        // didSet would ask the helper for messages; previews have none.
        let phase = self.phase
        self.phase = .launching
        selectedConversationID = id
        self.phase = phase
    }
}

/// Decrypted pictures and files, in memory only, with one download per media
/// ID however many views ask at once.
final class MediaCache: @unchecked Sendable {
    private let cache = NSCache<NSString, NSData>()
    private var inFlight: [String: Task<Data?, Never>] = [:]
    private let lock = NSLock()

    init() {
        cache.totalCostLimit = 400 * 1024 * 1024
    }

    func data(for mediaID: String, fetch: @escaping @Sendable () async throws -> Data?) async -> Data? {
        if let hit = cache.object(forKey: mediaID as NSString) { return hit as Data }
        let task: Task<Data?, Never> = lock.withLock {
            if let existing = inFlight[mediaID] { return existing }
            let task = Task { try? await fetch() }
            inFlight[mediaID] = task
            return task
        }
        let data = await task.value
        lock.withLock { inFlight[mediaID] = nil }
        if let data { cache.setObject(data as NSData, forKey: mediaID as NSString, cost: data.count) }
        return data
    }

    func removeAll() {
        cache.removeAllObjects()
    }
}
