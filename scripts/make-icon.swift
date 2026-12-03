// Renders the app icon (the same mark as the welcome screen) to an .icns.
// Run: swift scripts/make-icon.swift App/Resources/Relay.icns
import AppKit
import SwiftUI

struct Mark: View {
    var size: CGFloat
    var body: some View {
        let inset = size * 0.1
        ZStack {
            RoundedRectangle(cornerRadius: (size - inset * 2) * 0.225, style: .continuous)
                .fill(LinearGradient(colors: [Color(red: 0.25, green: 0.56, blue: 1.0), Color(red: 0.08, green: 0.31, blue: 0.84)],
                                     startPoint: .top, endPoint: .bottom))
                .shadow(color: .black.opacity(0.25), radius: size * 0.02, y: size * 0.01)
                .padding(inset)
            Image(systemName: "bubble.left.and.bubble.right.fill")
                .font(.system(size: size * 0.36, weight: .semibold))
                .foregroundStyle(.white)
                .offset(y: size * 0.015)
        }
        .frame(width: size, height: size)
    }
}

@MainActor func render(_ size: Int, to url: URL) {
    let renderer = ImageRenderer(content: Mark(size: CGFloat(size)))
    renderer.scale = 1
    guard let image = renderer.cgImage else { fatalError("render failed") }
    let rep = NSBitmapImageRep(cgImage: image)
    try! rep.representation(using: .png, properties: [:])!.write(to: url)
}

let out = URL(fileURLWithPath: CommandLine.arguments[1])
let set = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("Relay.iconset")
try? FileManager.default.removeItem(at: set)
try! FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
MainActor.assumeIsolated {
    for base in [16, 32, 128, 256, 512] {
        render(base, to: set.appendingPathComponent("icon_\(base)x\(base).png"))
        render(base * 2, to: set.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
    }
}
let task = Process()
task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
task.arguments = ["-c", "icns", set.path, "-o", out.path]
try! task.run()
task.waitUntilExit()
print(task.terminationStatus == 0 ? "wrote \(out.path)" : "iconutil failed")
