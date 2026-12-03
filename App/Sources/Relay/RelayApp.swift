import AppKit
import RelayCore
import SwiftUI
import UserNotifications

@main
struct RelayApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("Relay", id: "main") {
            RootView()
                .environment(delegate.model)
                .environment(delegate.lock)
                .frame(minWidth: 760, minHeight: 480)
        }
        .defaultSize(width: 1040, height: 700)
        // No saved window state: AppKit's restoration keeps a snapshot of the
        // window's contents on disk.
        .restorationBehavior(.disabled)
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands { RelayCommands(model: delegate.model, lock: delegate.lock) }

        Settings {
            SettingsView()
                .environment(delegate.model)
                .environment(delegate.lock)
        }
        .restorationBehavior(.disabled)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    let model: RelayModel
    let lock = LockController()
    private var badgeObservation: Task<Void, Never>?

    override init() {
        let demo = CommandLine.arguments.contains("--demo")
        model = RelayModel(store: demo ? MemorySessionStore() : KeychainSessionStore(),
                           mutedStore: demo ? MemorySessionStore() : KeychainSessionStore(account: "muted-conversations"),
                           accountStore: demo ? MemorySessionStore() : KeychainSessionStore(account: "google-account")) {
            try ProcessTransport(executable: AppDelegate.helperURL()) { line in
                Task { @MainActor in AppDelegate.shared?.model.appendLog(line) }
            }
        }
        super.init()
        AppDelegate.shared = self
        let session = KeychainSessionStore()
        lock.hasAccount = { [weak self] in
            guard let self else { return false }
            // Paired now, or a pairing saved from before (checked without opening it).
            switch model.phase {
            case .ready, .connecting: return true
            case .signedOut, .scanning, .pairing: return false
            case .launching: return session.exists()
            }
        }
        lock.onChange = { [weak self] locked in
            guard let self else { return }
            model.isLocked = locked
            if locked {
                // What was shown while unlocked doesn't stay in Notification Center.
                if Bundle.main.bundleIdentifier != nil {
                    UNUserNotificationCenter.current().removeAllDeliveredNotifications()
                }
            } else if let id = pendingOpen {
                pendingOpen = nil
                open(id)
            }
        }
        if demo {
            SampleData.load(into: model)
            lock.disableForDemo()
        }
    }

    static weak var shared: AppDelegate?
    /// A notification clicked while locked opens its conversation after unlock.
    private var pendingOpen: String?

    private func open(_ conversationID: String) {
        guard let conversation = model.conversations[conversationID] else { return }
        model.folder = conversation.folder
        model.selectedConversationID = conversationID
    }

    /// The helper ships inside the signed bundle. Outside a bundle (swift run
    /// during development) a debug build may point at a locally built one.
    static func helperURL() -> URL {
        let bundled = Bundle.main.bundleURL.appending(path: "Contents/Helpers/relay-core")
        #if DEBUG
        if !FileManager.default.isExecutableFile(atPath: bundled.path),
           let override = ProcessInfo.processInfo.environment["RELAY_CORE"] {
            return URL(filePath: override)
        }
        #endif
        return bundled
    }

    /// `relay://pair` from the Relay Sign-in extension in Chrome.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.scheme == "relay" {
            Task {
                // Only a sign-in that opened brings Relay forward; junk doesn't get to.
                if await model.receiveBrowserSignIn(url) { NSApp.activate() }
            }
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Builds before in-memory playback left videos here; clear any that remain.
        try? FileManager.default.removeItem(at: FileManager.default.temporaryDirectory.appending(path: "playback"))
        WindowPrivacy.start(demo: CommandLine.arguments.contains("--demo"))
        if CommandLine.arguments.contains("--self-test") {
            Task { await SelfTest.run() }
            return
        }
        // Notification Center needs a real bundle; an unbundled debug run skips it.
        if Bundle.main.bundleIdentifier != nil {
            let center = UNUserNotificationCenter.current()
            center.delegate = self
            center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
        }

        model.onIncomingMessage = { [weak self] conversation, message in
            self?.notify(conversation, message)
        }
        if !CommandLine.arguments.contains("--demo") {
            model.start()
        }
        lock.start()
        observeBadge()
        Snapshot.runIfAsked()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        model.appIsActive = true
    }

    func applicationDidResignActive(_ notification: Notification) {
        model.appIsActive = false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            for window in sender.windows where window.canBecomeMain {
                window.makeKeyAndOrderFront(nil)
                return false
            }
        }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Task {
            await model.stop()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    // MARK: Dock badge

    private func observeBadge() {
        badgeObservation = Task { [weak self] in
            while !Task.isCancelled, let self {
                await withCheckedContinuation { continuation in
                    let count = withObservationTracking {
                        self.model.unreadCount
                    } onChange: {
                        continuation.resume()
                    }
                    NSApp.dockTile.badgeLabel = count > 0 ? String(count) : nil
                }
            }
        }
    }

    // MARK: Notifications

    private func notify(_ conversation: Conversation, _ message: Message) {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: Preferences.notifications) as? Bool ?? true else { return }
        let detail = NotificationDetail(rawValue: defaults.string(forKey: Preferences.notificationDetail) ?? "") ?? .none
        let content = UNMutableNotificationContent()
        // Whatever goes in here is kept in macOS's notification database.
        if lock.isLocked || detail == .none {
            content.title = "Relay"
            content.body = "New message"
        } else if detail == .sender {
            content.title = "Relay"
            content.body = "New message from \(conversation.displayName)"
        } else {
            content.title = conversation.displayName
            if conversation.isGroup, let sender = conversation.participant(message.participantID) {
                content.subtitle = sender.shortName
            }
            content.body = message.hasText ? message.text : (message.media.isEmpty ? "New message" : "Sent an attachment")
        }
        content.sound = .default
        content.threadIdentifier = detail == .none ? "relay" : conversation.id
        content.userInfo = ["conversationID": conversation.id]
        guard Bundle.main.bundleIdentifier != nil else { return }
        let request = UNNotificationRequest(identifier: message.id, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let id = response.notification.request.content.userInfo["conversationID"] as? String
        await MainActor.run {
            NSApp.activate()
            guard let id else { return }
            if lock.isLocked {
                pendingOpen = id
            } else {
                open(id)
            }
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        // In front and showing that conversation already: stay quiet.
        let id = notification.request.content.userInfo["conversationID"] as? String
        let viewing = await MainActor.run { model.isViewing(id) }
        return viewing ? [] : [.banner, .sound]
    }
}

enum Preferences {
    static let notifications = "notificationsEnabled"
    static let notificationDetail = "notificationDetail"
    static let hideFromCapture = "hideFromCapture"
    static let requireUnlock = "requireUnlock"
    static let lockWhenAway = "lockWhenAway"
    static let enterToSend = "enterToSend"
}

enum NotificationDetail: String {
    case none, sender, full
}

/// Keeps every Relay window (sheets, popovers and Settings included) out of
/// screenshots, recordings and screen sharing while the setting is on, and
/// keeps AppKit from saving window state.
@MainActor
enum WindowPrivacy {
    private static var observers: [NSObjectProtocol] = []
    private static var demo = false

    static func start(demo: Bool) {
        self.demo = demo
        UserDefaults.standard.set(false, forKey: "NSQuitAlwaysKeepsWindows")
        let center = NotificationCenter.default
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification,
                     NSWindow.willBeginSheetNotification, NSWindow.didUpdateNotification,
                     UserDefaults.didChangeNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { apply() }
            })
        }
        apply()
    }

    static func apply() {
        // The demo's made-up people stay capturable, for screenshots of the app.
        let hide = !demo && (UserDefaults.standard.object(forKey: Preferences.hideFromCapture) as? Bool ?? true)
        let wanted: NSWindow.SharingType = hide ? .none : .readOnly
        for window in NSApp.windows where window.sharingType != wanted || window.isRestorable {
            window.sharingType = wanted
            window.isRestorable = false
        }
    }
}

struct RelayCommands: Commands {
    let model: RelayModel
    let lock: LockController
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Message") {
                NotificationCenter.default.post(name: .relayNewMessage, object: nil)
            }
            .keyboardShortcut("n")
            .disabled(model.phase != .ready || lock.isLocked)
        }
        CommandMenu("Conversation") {
            let selected = model.selectedConversation
            Button("Find") {
                NotificationCenter.default.post(name: .relayFind, object: nil)
            }
            .keyboardShortcut("f")
            .disabled(lock.isLocked)
            Divider()
            Button(selected?.folder == .archive ? "Move to Inbox" : "Archive") {
                guard let selected else { return }
                Task { await model.update(selected.id, action: selected.folder == .archive ? "unarchive" : "archive") }
            }
            .keyboardShortcut("e")
            .disabled(selected == nil || lock.isLocked)
            Button(selected?.muted == true ? "Unmute" : "Mute") {
                guard let selected else { return }
                Task { await model.update(selected.id, action: selected.muted ? "unmute" : "mute") }
            }
            .keyboardShortcut("m", modifiers: [.command, .shift])
            .disabled(selected == nil || lock.isLocked)
            Button("Mark as Unread") {
                if let selected { model.markUnread(selected.id) }
            }
            .keyboardShortcut("u", modifiers: [.command, .shift])
            .disabled(selected == nil || lock.isLocked)
            Divider()
            Button("Next Conversation") { step(1) }
                .keyboardShortcut(.downArrow, modifiers: [.command, .option])
                .disabled(lock.isLocked)
            Button("Previous Conversation") { step(-1) }
                .keyboardShortcut(.upArrow, modifiers: [.command, .option])
                .disabled(lock.isLocked)
        }
        CommandGroup(after: .appSettings) {
            Button("Lock Relay") { lock.lock() }
                .keyboardShortcut("l", modifiers: [.command, .control])
                .disabled(!lock.canLock)
        }
    }

    private func step(_ delta: Int) {
        let list = model.visibleConversations
        guard !list.isEmpty else { return }
        let index = model.selectedConversationID.flatMap { id in list.firstIndex { $0.id == id } } ?? (delta > 0 ? -1 : list.count)
        let next = min(max(index + delta, 0), list.count - 1)
        model.selectedConversationID = list[next].id
    }
}

extension Notification.Name {
    static let relayNewMessage = Notification.Name("RelayNewMessage")
    static let relayFind = Notification.Name("RelayFind")
}
