import RelayCore
import SwiftUI

/// One place for every size and colour, so the whole app sits on the same
/// 4-point grid and nothing is eyeballed per view.
enum Theme {
    // MARK: Grid

    static let unit: CGFloat = 4
    static let gutter: CGFloat = 16          // window edges, list insets
    static let rowPadding: CGFloat = 10       // vertical padding in a conversation row
    static let listAvatar: CGFloat = 40
    static let headerAvatar: CGFloat = 28
    static let bubbleAvatar: CGFloat = 28
    static let avatarGap: CGFloat = 8         // between an avatar and its bubble or text

    // MARK: Bubbles

    static let bubbleRadius: CGFloat = 18
    static let bubbleTightRadius: CGFloat = 6 // the corner facing a neighbour in a run
    static let bubbleHPadding: CGFloat = 12
    static let bubbleVPadding: CGFloat = 8
    static let bubbleMaxWidth: CGFloat = 520
    static let bubbleWidthFraction: CGFloat = 0.72
    static let runSpacing: CGFloat = 2        // between bubbles of one run
    static let groupSpacing: CGFloat = 12     // between runs
    static let mediaMaxSide: CGFloat = 300
    static let mediaRadius: CGFloat = 16

    // MARK: Composer

    static let composerRadius: CGFloat = 20
    static let composerMinHeight: CGFloat = 40
    static let sendButton: CGFloat = 30

    // MARK: Colour

    /// Outgoing RCS chat: a deep, calm blue.
    static let outgoingRCS = LinearGradient(
        colors: [Color(red: 0.16, green: 0.45, blue: 0.98), Color(red: 0.10, green: 0.36, blue: 0.90)],
        startPoint: .top, endPoint: .bottom)
    /// Outgoing SMS/MMS: green-teal, so "this went as a text" reads at a glance.
    static let outgoingSMS = LinearGradient(
        colors: [Color(red: 0.13, green: 0.66, blue: 0.47), Color(red: 0.08, green: 0.57, blue: 0.40)],
        startPoint: .top, endPoint: .bottom)
    static let incoming = Color(nsColor: .init(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(white: 0.22, alpha: 1)
            : NSColor(white: 0.915, alpha: 1)
    })
    static let failed = Color(red: 0.92, green: 0.26, blue: 0.24)
    static let accent = Color(red: 0.16, green: 0.45, blue: 0.98)
    static let unreadDot = Color(red: 0.16, green: 0.45, blue: 0.98)

    /// A stable avatar colour for a name when the phone didn't send one.
    static func avatarColor(hex: String?, seed: String) -> Color {
        if let hex, let color = Color(hex: hex) { return color }
        let palette: [Color] = [
            Color(red: 0.93, green: 0.42, blue: 0.36), Color(red: 0.96, green: 0.60, blue: 0.25),
            Color(red: 0.36, green: 0.72, blue: 0.40), Color(red: 0.22, green: 0.66, blue: 0.80),
            Color(red: 0.40, green: 0.52, blue: 0.94), Color(red: 0.62, green: 0.44, blue: 0.90),
            Color(red: 0.88, green: 0.40, blue: 0.66), Color(red: 0.50, green: 0.56, blue: 0.62),
        ]
        var hash: UInt64 = 1469598103934665603
        for byte in seed.utf8 { hash = (hash ^ UInt64(byte)) &* 1099511628211 }
        return palette[Int(hash % UInt64(palette.count))]
    }
}

extension Color {
    init?(hex: String) {
        var text = hex.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count == 6, let value = UInt32(text, radix: 16) else { return nil }
        self.init(
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255)
    }
}

/// A bubble whose corners tighten where it touches the bubble above or below,
/// so a run of messages reads as one block.
struct BubbleShape: Shape {
    var fromMe: Bool
    var position: MessageRow.Position

    func path(in rect: CGRect) -> Path {
        let big = Theme.bubbleRadius
        let small = Theme.bubbleTightRadius
        let topJoined = position == .middle || position == .last
        let bottomJoined = position == .middle || position == .first
        // Only the sender's side tightens; the other side stays round.
        let topLeading = !fromMe && topJoined ? small : big
        let bottomLeading = !fromMe && bottomJoined ? small : big
        let topTrailing = fromMe && topJoined ? small : big
        let bottomTrailing = fromMe && bottomJoined ? small : big
        let radii = RectangleCornerRadii(topLeading: topLeading, bottomLeading: bottomLeading,
                                         bottomTrailing: bottomTrailing, topTrailing: topTrailing)
        return UnevenRoundedRectangle(cornerRadii: radii, style: .continuous).path(in: rect)
    }
}

