import RelayCore
import SwiftUI

struct SettingsView: View {
    @Environment(LockController.self) private var lock

    var body: some View {
        // Settings can weaken the lock and shows account details, so it sits
        // behind the same lock as the messages.
        if lock.isLocked {
            LockedView()
                .frame(width: 520, height: 320)
        } else {
            tabs
        }
    }

    private var tabs: some View {
        TabView {
            GeneralSettings()
                .tabItem { Label("General", systemImage: "gearshape") }
            PrivacySettings()
                .tabItem { Label("Privacy", systemImage: "lock.shield") }
            AccountSettings()
                .tabItem { Label("Account", systemImage: "iphone") }
            DiagnosticsSettings()
                .tabItem { Label("Diagnostics", systemImage: "stethoscope") }
        }
        .frame(width: 520)
        .scenePadding()
    }
}

private struct GeneralSettings: View {
    @AppStorage(Preferences.enterToSend) private var enterToSend = true
    @AppStorage(Preferences.notifications) private var notifications = true

    var body: some View {
        Form {
            Toggle("Press Return to send", isOn: $enterToSend)
            Text(enterToSend ? "Shift-Return starts a new line." : "Shift-Return sends; Return starts a new line.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Toggle("Show notifications for new messages", isOn: $notifications)
        }
        .formStyle(.grouped)
        .frame(height: 200)
    }
}

private struct PrivacySettings: View {
    @Environment(LockController.self) private var lock
    @AppStorage(Preferences.notificationDetail) private var detail = NotificationDetail.none.rawValue
    @AppStorage(Preferences.hideFromCapture) private var hideFromCapture = true
    @AppStorage(Preferences.lockWhenAway) private var lockWhenAway = true
    @State private var requireUnlock = true

    var body: some View {
        Form {
            Section {
                Toggle("Require Touch ID to open Relay", isOn: Binding(
                    get: { requireUnlock },
                    set: { value in
                        Task {
                            if await lock.setRequireUnlock(value) { requireUnlock = value }
                        }
                    }))
                Toggle("Lock when the Mac sleeps or its screen locks", isOn: $lockWhenAway)
                    .disabled(!requireUnlock)
            } footer: {
                Text("Turning the lock off asks for Touch ID or your password first.")
            }
            Section {
                Picker("Notifications show", selection: $detail) {
                    Text("Only \u{201C}New message\u{201D}").tag(NotificationDetail.none.rawValue)
                    Text("Who wrote").tag(NotificationDetail.sender.rawValue)
                    Text("Who wrote and what").tag(NotificationDetail.full.rawValue)
                }
            } footer: {
                Text("macOS keeps delivered notifications in its own database, which an administrator can read. While Relay is locked, notifications say only \u{201C}New message\u{201D} whatever this is set to.")
            }
            Section {
                Toggle("Hide Relay's windows from screenshots and screen sharing", isOn: $hideFromCapture)
            } footer: {
                Text("Asks macOS to leave Relay out of screenshots, recordings and shared screens. Most capture tools honour it; macOS doesn't promise all will. Notification banners are drawn by macOS, not Relay, so this doesn't cover them.")
            }
            Section("What Relay keeps") {
                LabeledContent("Pairing", value: KeychainSessionStore.sealsToThisMac ? "Keychain, sealed to this Mac" : "Keychain")
                LabeledContent("Messages and pictures", value: "Memory only, gone on quit")
                LabeledContent("Videos and voice notes", value: "Played from memory, never saved")
                LabeledContent("Muted chats", value: KeychainSessionStore.sealsToThisMac ? "Keychain, sealed to this Mac" : "Keychain")
                LabeledContent("Google account email", value: KeychainSessionStore.sealsToThisMac ? "Keychain, sealed to this Mac" : "Keychain")
                LabeledContent("Window snapshots", value: "Off")
                LabeledContent("Network", value: "Google's servers only")
            }
        }
        .formStyle(.grouped)
        .frame(height: 560)
        .onAppear { requireUnlock = lock.requireUnlock }
    }
}

private struct AccountSettings: View {
    @Environment(RelayModel.self) private var model
    @State private var confirming = false

    var body: some View {
        Form {
            Section {
                LabeledContent("Status", value: status)
                if !model.settings.sims.isEmpty {
                    ForEach(model.settings.sims, id: \.slot) { sim in
                        LabeledContent(sim.name.isEmpty ? "SIM \(sim.slot)" : sim.name, value: sim.number)
                    }
                }
                LabeledContent("Chat features (RCS)", value: model.settings.rcsEnabled ? "On" : "Off")
            }
            Section {
                Button("Sign Out and Unpair…", role: .destructive) { confirming = true }
                    .disabled(model.phase == .signedOut)
            } footer: {
                Text("Ends this Mac's pairing on your phone and deletes the pairing from the Keychain.")
            }
        }
        .formStyle(.grouped)
        .frame(height: 300)
        .confirmationDialog("Sign out of Relay?", isPresented: $confirming) {
            Button("Sign Out", role: .destructive) { Task { await model.signOut() } }
        } message: {
            Text("Your messages stay on your phone. You'll need to sign in and confirm on the phone again.")
        }
    }

    private var status: String {
        switch model.phase {
        case .ready: model.phoneResponding ? "Connected to your phone" : "Phone not responding"
        case .connecting: "Connecting…"
        case .pairing, .scanning: "Pairing…"
        case .signedOut: "Not signed in"
        case .launching: "Starting…"
        }
    }
}

private struct DiagnosticsSettings: View {
    @Environment(RelayModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.avatarGap) {
            Text("The connection engine's log for this session. It never contains message text, names, numbers or keys, and is never written to disk.")
                .font(.callout)
                .foregroundStyle(.secondary)
            ScrollView {
                Text(model.log.suffix(300).joined(separator: "\n"))
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Theme.avatarGap)
            }
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
            HStack {
                Text("Connection: \(model.connectionState)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Copy Log") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(model.log.joined(separator: "\n"), forType: .string)
                }
            }
        }
        .frame(height: 360)
        .padding(Theme.avatarGap)
    }
}
