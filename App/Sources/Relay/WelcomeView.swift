import CoreImage.CIFilterBuiltins
import RelayCore
import SwiftUI

/// First run and after signing out: what Relay is, then Google's sign-in
/// inside the window, then the emoji to tap on the phone. A QR code stays as
/// the way in where Google still offers one.
struct WelcomeView: View {
    @Environment(RelayModel.self) private var model
    @State private var signingIn = false
    /// Which way the last sign-in went, so Try Again goes back the same way.
    @State private var lastViaChrome = false

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: Theme.gutter)
            Group {
                if case .scanning(let code) = model.phase {
                    QRStep(code: code) {
                        Task { await model.cancelPairing() }
                    } onUseGoogle: {
                        Task {
                            await model.cancelPairing()
                            signingIn = true
                        }
                    }
                    .frame(maxWidth: 420)
                } else if case .pairing(let emoji) = model.phase {
                    PairingStep(emoji: emoji, account: model.signedInAs) {
                        SignInSession.reset()
                        Task { await model.cancelPairing() }
                    }
                    .frame(maxWidth: 420)
                } else if model.browserHandoff != nil {
                    ChromeStep(code: model.browserHandoff?.code ?? "", error: model.pairingError) {
                        if let url = model.browserHandoff?.startURL { Chrome.open(url) }
                    } onCancel: {
                        model.cancelBrowserSignIn()
                    }
                    .frame(maxWidth: 440)
                    .transition(.opacity)
                } else if signingIn {
                    GoogleSignInStep(hint: model.rememberedAccount) { cookies, account in
                        signingIn = false
                        Task { await model.pair(cookies: cookies, account: account) }
                    } onBack: {
                        SignInSession.reset()
                        signingIn = false
                    }
                    .transition(.opacity)
                } else {
                    intro
                        .frame(maxWidth: 420)
                }
            }
            Spacer(minLength: Theme.gutter)
            footer
        }
        .padding(Theme.gutter * 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
        .animation(.smooth(duration: 0.3), value: signingIn)
        .onChange(of: model.phase) { _, phase in
            switch phase {
            case .pairing(let emoji):
                signingIn = false
                // The moment to look at the phone: say so even if Relay is behind other windows.
                if emoji != nil {
                    NSSound(named: "Glass")?.play()
                    NSApp.requestUserAttention(.informationalRequest)
                }
            case .scanning:
                // QR pairing holds no Google sign-in, so none is kept beside it.
                SignInSession.reset()
            case .signedOut where !model.retryKeepsSignIn:
                // Wrong account or a rejected sign-in: the next try starts fresh.
                SignInSession.reset()
            default:
                break
            }
        }
    }

    private var intro: some View {
        VStack(spacing: 0) {
            AppMark()
                .padding(.bottom, Theme.gutter + Theme.unit)
            Text("Relay")
                .font(.system(size: 30, weight: .bold, design: .rounded))
            Text("Your texts from Google Messages, on your Mac.")
                .font(.title3)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.top, Theme.unit)

            VStack(alignment: .leading, spacing: Theme.gutter) {
                StepRow(number: 1, title: "Sign in to Google",
                        detail: "With the account Google Messages uses on your phone.")
                StepRow(number: 2, title: "Tap the matching emoji on your phone",
                        detail: "Google Messages asks which emoji Relay is showing.")
            }
            .padding(.vertical, Theme.gutter * 2)

            if let error = model.pairingError ?? model.lastError {
                Label(error, systemImage: "exclamationmark.circle.fill")
                    .font(.callout)
                    .foregroundStyle(Theme.failed)
                    .multilineTextAlignment(.leading)
                    .padding(.bottom, Theme.gutter)
            }

            Button {
                if lastViaChrome && model.pairingError != nil && Chrome.isInstalled {
                    Chrome.open(model.startBrowserSignIn())
                } else {
                    lastViaChrome = false
                    signingIn = true
                }
            } label: {
                Label(model.pairingError == nil ? "Sign in with Google" : "Try Again",
                      systemImage: model.pairingError == nil ? "person.crop.circle" : "arrow.clockwise")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.extraLarge)
            .keyboardShortcut(.defaultAction)

            if Chrome.isInstalled {
                Button("Use Chrome instead, so your passkey works") {
                    lastViaChrome = true
                    Chrome.open(model.startBrowserSignIn())
                }
                .buttonStyle(.link)
                .font(.callout)
                .padding(.top, Theme.gutter)
            }

            Button("Pair with a QR code instead") {
                Task { await model.pairWithQR() }
            }
            .buttonStyle(.link)
            .font(.callout)
            .padding(.top, Theme.gutter)
        }
    }

    private var footer: some View {
        Label {
            Text("Your pairing is kept in your Mac's Keychain, sealed to this Mac. Messages are held in memory and gone when Relay quits. Google sees this Mac as Messages for web.")
        } icon: {
            Image(systemName: "lock.shield")
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .frame(maxWidth: 460)
        .multilineTextAlignment(.leading)
    }
}

private struct StepRow: View {
    var number: Int
    var title: String
    var detail: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.avatarGap + Theme.unit) {
            Text("\(number)")
                .font(.callout.weight(.semibold).monospacedDigit())
                .foregroundStyle(.white)
                .frame(width: 24, height: 24)
                .background(Circle().fill(Theme.accent))
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 5 }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
    }
}

private struct QRStep: View {
    var code: String?
    var onCancel: () -> Void
    var onUseGoogle: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(.white)
                    .shadow(color: .black.opacity(0.12), radius: 14, y: 5)
                if let code, let image = QRImage.make(code) {
                    Image(nsImage: image)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .padding(18)
                        .transition(.opacity)
                        .id(code)
                        .accessibilityLabel("Pairing code")
                } else {
                    ProgressView().controlSize(.regular)
                }
            }
            .frame(width: 236, height: 236)
            .animation(.easeInOut(duration: 0.25), value: code)
            .padding(.bottom, Theme.gutter * 2)

            Text("Scan with your phone")
                .font(.title2.weight(.semibold))
            Text("In Google Messages, tap your profile picture, then Device pairing, then QR code scanner. The code changes every 30 seconds.")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, Theme.unit + 2)

            HStack(spacing: Theme.gutter) {
                Button("Cancel", role: .cancel, action: onCancel)
                    .controlSize(.large)
                Button("Sign in with Google instead", action: onUseGoogle)
                    .buttonStyle(.link)
            }
            .padding(.top, Theme.gutter * 2)
        }
    }
}

/// A crisp QR code from a string, drawn on the Mac; the code never leaves it.
enum QRImage {
    static func make(_ text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        let rep = NSCIImageRep(ciImage: scaled)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }
}

private struct PairingStep: View {
    var emoji: String?
    var account: String?
    var onCancel: () -> Void
    @State private var pulse = false

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Circle()
                    .fill(Theme.accent.opacity(0.10))
                    .frame(width: 168, height: 168)
                    .scaleEffect(pulse ? 1.06 : 1)
                Circle()
                    .fill(.background)
                    .shadow(color: .black.opacity(0.10), radius: 12, y: 4)
                    .frame(width: 128, height: 128)
                if let emoji {
                    Text(emoji)
                        .font(.system(size: 64))
                        .transition(.scale.combined(with: .opacity))
                } else {
                    ProgressView().controlSize(.regular)
                }
            }
            .animation(.spring(duration: 0.4), value: emoji)
            .onAppear {
                withAnimation(.easeInOut(duration: 1.6).repeatForever(autoreverses: true)) { pulse = true }
            }
            .padding(.bottom, Theme.gutter * 2)

            if let account {
                Label("Signed in as \(account)", systemImage: "person.crop.circle.badge.checkmark")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.bottom, Theme.unit + 2)
            }
            Text(emoji == nil ? "Finding your phone…" : "Tap this emoji on your phone")
                .font(.title2.weight(.semibold))
            Text(emoji == nil
                 ? "Keep your phone unlocked. Google Messages will ask you to confirm."
                 : "Google Messages on your phone shows a few emoji. Tap the one that matches.")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.top, Theme.unit + 2)

            Button("Cancel", role: .cancel, action: onCancel)
                .controlSize(.large)
                .padding(.top, Theme.gutter * 2)
        }
    }
}

/// The app icon's mark, drawn rather than loaded so it is crisp at any size.
struct AppMark: View {
    var size: CGFloat = 88

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
                .fill(LinearGradient(colors: [Color(red: 0.23, green: 0.53, blue: 1.0), Color(red: 0.09, green: 0.33, blue: 0.86)],
                                     startPoint: .top, endPoint: .bottom))
                .shadow(color: Theme.accent.opacity(0.35), radius: size * 0.12, y: size * 0.05)
            Image(systemName: "bubble.left.and.bubble.right.fill")
                .font(.system(size: size * 0.42, weight: .semibold))
                .foregroundStyle(.white)
                .offset(y: size * 0.02)
        }
        .frame(width: size, height: size)
    }
}

/// Google Chrome, where the Relay Sign-in extension runs.
@MainActor
enum Chrome {
    static let bundleID = "com.google.Chrome"

    static var isInstalled: Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) != nil
    }

    static func open(_ url: URL) {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.open([url], withApplicationAt: app, configuration: configuration)
    }

    /// The extension's folder inside Relay, shown in Finder for adding to Chrome.
    static var extensionFolder: URL? {
        Bundle.main.resourceURL?.appendingPathComponent("Relay Sign-in for Chrome", isDirectory: true)
    }
}

/// Waiting for Chrome: sign in there (passkeys work), then the extension's
/// Send to Relay button hands the sign-in back, sealed to this attempt.
private struct ChromeStep: View {
    var code: String
    var error: String?
    var onOpenAgain: () -> Void
    var onCancel: () -> Void
    @State private var showingSetup = false

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Circle()
                    .fill(Theme.accent.opacity(0.10))
                    .frame(width: 120, height: 120)
                Image(systemName: "person.badge.key.fill")
                    .font(.system(size: 44, weight: .medium))
                    .foregroundStyle(Theme.accent)
            }
            .padding(.bottom, Theme.gutter * 2)

            Text("Finish in Chrome")
                .font(.title2.weight(.semibold))

            VStack(alignment: .leading, spacing: Theme.gutter) {
                StepRow(number: 1, title: "Sign in to Google in Chrome",
                        detail: "Your passkey works there.")
                StepRow(number: 2, title: "Click Send to Relay if it shows \(code)",
                        detail: "Relay Sign-in shows it at the top of the Messages page, sealed so only this Relay can open it.")
            }
            .padding(.vertical, Theme.gutter * 2)

            if let error {
                Label(error, systemImage: "exclamationmark.circle.fill")
                    .font(.callout)
                    .foregroundStyle(Theme.failed)
                    .padding(.bottom, Theme.gutter)
            }

            HStack(spacing: Theme.gutter) {
                Button("Cancel", role: .cancel, action: onCancel)
                    .controlSize(.large)
                    .keyboardShortcut(.cancelAction)
                Button("Open Chrome Again", action: onOpenAgain)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
            }

            Button(showingSetup ? "Hide the extension setup" : "No Send to Relay button? Add the extension") {
                withAnimation(.smooth(duration: 0.25)) { showingSetup.toggle() }
            }
            .buttonStyle(.link)
            .font(.callout)
            .padding(.top, Theme.gutter * 2)

            if showingSetup {
                VStack(spacing: Theme.unit + 4) {
                    Text("Once, in Chrome: open chrome://extensions, turn on Developer mode, then drag the Relay Sign-in folder onto that page.")
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: Theme.gutter) {
                        Button("Show the Extension in Finder") {
                            if let folder = Chrome.extensionFolder {
                                NSWorkspace.shared.activateFileViewerSelecting([folder])
                            }
                        }
                        Button("Copy chrome://extensions") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString("chrome://extensions", forType: .string)
                        }
                    }
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.top, Theme.unit + 4)
                .transition(.opacity)
            }
        }
    }
}
