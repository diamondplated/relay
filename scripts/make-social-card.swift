// Renders the repository's social preview card (1280x640), drawn in code like
// the app icon. Run: swift scripts/make-social-card.swift docs/social-preview.png
import AppKit
import SwiftUI

struct Card: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.07, green: 0.08, blue: 0.11), Color(red: 0.10, green: 0.13, blue: 0.21)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            Circle()
                .fill(Color(red: 0.20, green: 0.45, blue: 1.0).opacity(0.22))
                .frame(width: 760, height: 760)
                .blur(radius: 120)
                .offset(x: -380, y: -60)
            HStack(spacing: 64) {
                ZStack {
                    RoundedRectangle(cornerRadius: 60, style: .continuous)
                        .fill(LinearGradient(colors: [Color(red: 0.25, green: 0.56, blue: 1.0), Color(red: 0.08, green: 0.31, blue: 0.84)],
                                             startPoint: .top, endPoint: .bottom))
                        .shadow(color: Color(red: 0.2, green: 0.45, blue: 1).opacity(0.55), radius: 40, y: 14)
                    Image(systemName: "bubble.left.and.bubble.right.fill")
                        .font(.system(size: 112, weight: .semibold))
                        .foregroundStyle(.white)
                        .offset(y: 4)
                }
                .frame(width: 268, height: 268)

                VStack(alignment: .leading, spacing: 0) {
                    Text("Relay")
                        .font(.system(size: 104, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                    Text("Google Messages on your Mac.\nNothing readable ever touches the disk.")
                        .font(.system(size: 34, weight: .medium))
                        .foregroundStyle(.white.opacity(0.78))
                        .lineSpacing(6)
                        .padding(.top, 8)
                    HStack(spacing: 14) {
                        chip("touchid", "Touch ID lock")
                        chip("qrcode", "QR pairing")
                        chip("lock.shield", "Sealed to this Mac")
                    }
                    .padding(.top, 40)
                }
            }
            .padding(.horizontal, 88)
        }
        .frame(width: 1280, height: 640)
    }

    func chip(_ symbol: String, _ text: String) -> some View {
        Label(text, systemImage: symbol)
            .font(.system(size: 22, weight: .semibold))
            .foregroundStyle(.white.opacity(0.92))
            .padding(.horizontal, 18)
            .padding(.vertical, 11)
            .background(.white.opacity(0.10), in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.16), lineWidth: 1))
    }
}

MainActor.assumeIsolated {
    let renderer = ImageRenderer(content: Card())
    renderer.scale = 1
    guard let image = renderer.cgImage else { fatalError("render failed") }
    let rep = NSBitmapImageRep(cgImage: image)
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
}
