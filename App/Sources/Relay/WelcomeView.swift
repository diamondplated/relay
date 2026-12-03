import RelayCore
import SwiftUI

/// First run and after signing out: what Relay is, then Google sign-in, then
/// the emoji confirmation on the phone.
struct WelcomeView: View {
    @Environment(RelayModel.self) private var model
    @State private var showingSignIn = false

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: Theme.gutter)
            Group {
                if case .pairing(let emoji) = model.phase {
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
                StepRow(number: 1, title: "Sign in to Google",
                        detail: "Use the account Google Messages uses on your phone.")
                StepRow(number: 2, title: "Confirm on your phone",
                        detail: "Messages shows a few emoji. Tap the one Relay shows you.")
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
                showingSignIn = true
            } label: {
                Text("Sign in with Google")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.extraLarge)
            .keyboardShortcut(.defaultAction)
        }
    }

    private var footer: some View {
        Label {
            Text("Your pairing is kept in your Mac's Keychain. Messages are held in memory and gone when Relay quits. Google sees this Mac as Messages for web.")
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
