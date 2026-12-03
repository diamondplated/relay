import CoreImage.CIFilterBuiltins
import RelayCore
import SwiftUI

/// First run and after signing out: what Relay is, then a QR code for the
/// phone to scan. Google sign-in with an emoji confirmation stays as the way
/// in for accounts where Google no longer offers the code.
struct WelcomeView: View {
    @Environment(RelayModel.self) private var model
    @State private var showingSignIn = false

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
                            showingSignIn = true
                        }
                    }
                } else if case .pairing(let emoji) = model.phase {
                    PairingStep(emoji: emoji) {
                        Task { await model.cancelPairing() }
                    }
                } else {
                    intro
                }
            }
            .frame(maxWidth: 420)
            Spacer(minLength: Theme.gutter)
            footer
        }
        .padding(Theme.gutter * 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
        .sheet(isPresented: $showingSignIn) {
            GoogleSignInSheet { cookies in
                showingSignIn = false
                Task { await model.pair(cookies: cookies) }
            } onCancel: {
                showingSignIn = false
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
                StepRow(number: 1, title: "Open Google Messages on your phone",
                        detail: "Tap your profile picture, then Device pairing.")
                StepRow(number: 2, title: "Scan the code Relay shows",
                        detail: "No Google password is typed here, and none is kept.")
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
                Task { await model.pairWithQR() }
            } label: {
                Label("Show QR Code", systemImage: "qrcode")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.extraLarge)
            .keyboardShortcut(.defaultAction)

            Button("Your phone has no QR scanner? Sign in with Google instead") {
                showingSignIn = true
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

            Text(emoji == nil ? "Finding your phone…" : "Tap this emoji on your phone")
                .font(.title2.weight(.semibold))
            Text(emoji == nil
                 ? "Keep your phone unlocked with Google Messages open."
                 : "Google Messages on your phone is asking which emoji you see here.")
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
