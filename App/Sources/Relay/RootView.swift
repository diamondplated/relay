import RelayCore
import SwiftUI

struct RootView: View {
    @Environment(RelayModel.self) private var model
    @Environment(LockController.self) private var lock

    var body: some View {
        ZStack {
            if lock.isLocked {
                // Nothing behind the lock is drawn at all, so nothing can show through.
                LockedView()
                    .transition(.opacity)
            } else {
                content
                    .transition(.opacity)
            }
        }
        .animation(.smooth(duration: 0.25), value: lock.isLocked)
        .animation(.smooth(duration: 0.3), value: model.phase)
        .onChange(of: model.phase) { _, phase in
            // Paired: the Google sign-in in memory has done its job.
            if phase == .connecting || phase == .ready { SignInSession.reset() }
        }
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .launching:
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .signedOut, .pairing, .scanning:
            WelcomeView()
        case .connecting, .ready:
            MainView()
        }
    }
}

struct LockedView: View {
    @Environment(LockController.self) private var lock

    var body: some View {
        VStack(spacing: Theme.gutter) {
            Image(systemName: "lock.fill")
                .font(.system(size: 36, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(height: 44)
            Text("Relay is locked")
                .font(.title2.weight(.semibold))
            Text("Your messages stay hidden until you unlock.")
                .foregroundStyle(.secondary)
            Button {
                lock.unlock()
            } label: {
                Label("Unlock", systemImage: "touchid")
                    .frame(minWidth: 120)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
            .disabled(lock.isAuthenticating)
            .padding(.top, Theme.unit)
            if let failure = lock.failure {
                Text(failure)
                    .font(.callout)
                    .foregroundStyle(Theme.failed)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
    }
}

/// The thin strip at the top of the conversation pane for anything that needs
/// the user: the phone is offline, another browser took over, Google wants a
/// fresh sign-in, or an error.
struct StatusBanner: View {
    @Environment(RelayModel.self) private var model
    @State private var showingSignIn = false

    var body: some View {
        Group {
            if model.needsGoogleSignIn {
                banner("Google signed Relay out. Sign in again to keep your messages flowing.",
                       symbol: "person.crop.circle.badge.exclamationmark", tint: .orange,
                       action: ("Sign In", { showingSignIn = true }))
            } else if model.otherSessionActive {
                banner("Messages is open in another browser or app.",
                       symbol: "macwindow.on.rectangle", tint: .secondary,
                       action: ("Use Here", { Task { await model.useHere() } }))
            } else if model.phase == .ready && !model.phoneResponding {
                banner("Your phone isn't responding. Check that it's on and connected.",
                       symbol: "iphone.slash", tint: .orange, action: nil)
            } else if model.phase == .ready && (model.connectionState == "reconnecting" || model.connectionState == "disconnected") {
                banner("Reconnecting…", symbol: "arrow.triangle.2.circlepath", tint: .secondary, action: nil)
            } else if let error = model.lastError {
                banner(error, symbol: "exclamationmark.triangle", tint: .orange,
                       action: ("Dismiss", { model.dismissError() }))
            }
        }
        .sheet(isPresented: $showingSignIn) {
            GoogleSignInSheet(hint: model.rememberedAccount) { cookies, account in
                showingSignIn = false
                SignInSession.reset()
                Task { await model.refreshGoogleSignIn(cookies: cookies, account: account) }
            } onCancel: {
                showingSignIn = false
                SignInSession.reset()
            }
        }
    }

    private func banner(_ text: String, symbol: String, tint: Color, action: (String, () -> Void)?) -> some View {
        HStack(spacing: Theme.avatarGap) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .frame(width: 18)
            Text(text)
                .font(.callout)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let action {
                Button(action.0, action: action.1)
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, Theme.gutter)
        .padding(.vertical, Theme.avatarGap)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
    }
}
