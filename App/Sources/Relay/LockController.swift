import AppKit
import LocalAuthentication
import Observation

/// Keeps Relay's window covered until the owner proves it's them with Touch ID
/// or the Mac's password: at launch, and again after the Mac sleeps, the screen
/// locks or the screen saver starts. On by default; Settings can turn it off.
@MainActor
@Observable
final class LockController {
    private(set) var isLocked = false {
        didSet { if isLocked != oldValue { onChange?(isLocked) } }
    }
    /// Told every time Relay locks or unlocks.
    @ObservationIgnored var onChange: ((Bool) -> Void)?
    private(set) var isAuthenticating = false
    private(set) var failure: String?
    private var demo = false
    private var observers: [NSObjectProtocol] = []

    var requireUnlock: Bool {
        UserDefaults.standard.object(forKey: Preferences.requireUnlock) as? Bool ?? true
    }

    var lockWhenAway: Bool {
        UserDefaults.standard.object(forKey: Preferences.lockWhenAway) as? Bool ?? true
    }

    /// Whether a phone is paired. With nothing paired there is nothing behind
    /// the lock, so Relay doesn't ask for Touch ID until there is.
    @ObservationIgnored var hasAccount: () -> Bool = { true }

    var canLock: Bool { requireUnlock && !isLocked && !demo && hasAccount() }

    func disableForDemo() {
        demo = true
        isLocked = false
    }

    func start() {
        guard !demo else { return }
        if requireUnlock && hasAccount() {
            isLocked = true
            unlock()
        }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
                     NSWorkspace.sessionDidResignActiveNotification] {
            observers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.awayHappened() }
            })
        }
        let distributed = DistributedNotificationCenter.default()
        for name in ["com.apple.screenIsLocked", "com.apple.screensaver.didstart"] {
            observers.append(distributed.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.awayHappened() }
            })
        }
    }

    private func awayHappened() {
        if requireUnlock && lockWhenAway { lock() }
    }

    func lock() {
        guard requireUnlock, !demo, hasAccount() else { return }
        isLocked = true
        failure = nil
    }

    /// Asks for Touch ID (falling back to the login password). The prompt names Relay.
    func unlock() {
        guard isLocked, !isAuthenticating else { return }
        let context = LAContext()
        context.localizedFallbackTitle = "Use Password"
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            // No Touch ID and no password set: there is nothing to check against.
            isLocked = false
            return
        }
        isAuthenticating = true
        failure = nil
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "unlock your messages") { success, error in
            Task { @MainActor in
                self.isAuthenticating = false
                if success {
                    self.isLocked = false
                } else if let error = error as? LAError, error.code != .userCancel, error.code != .appCancel, error.code != .systemCancel {
                    self.failure = error.localizedDescription
                }
            }
        }
    }

    /// Turning the lock off is itself protected: prove it's you first.
    func setRequireUnlock(_ value: Bool) async -> Bool {
        if value {
            UserDefaults.standard.set(true, forKey: Preferences.requireUnlock)
            return true
        }
        let context = LAContext()
        do {
            try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "turn off the lock for Relay")
            UserDefaults.standard.set(false, forKey: Preferences.requireUnlock)
            return true
        } catch {
            return false
        }
    }
}
