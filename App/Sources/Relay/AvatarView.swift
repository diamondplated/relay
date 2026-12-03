import RelayCore
import SwiftUI

/// A round picture: the phone's photo when it sent one, otherwise initials on
/// the person's colour, otherwise a person symbol. Groups show two overlapping.
struct AvatarView: View {
    @Environment(RelayModel.self) private var model
    var conversation: Conversation?
    var participant: Participant?
    var size: CGFloat

    init(conversation: Conversation, size: CGFloat) {
        self.conversation = conversation
        self.participant = nil
        self.size = size
    }

    init(participant: Participant?, size: CGFloat) {
        self.conversation = nil
        self.participant = participant
        self.size = size
    }

    var body: some View {
        if let conversation, conversation.isGroup, conversation.avatarParticipantID == nil {
            GroupAvatar(conversation: conversation, size: size)
        } else {
            let person = participant ?? conversation?.avatarParticipant
            Single(name: person?.displayName ?? conversation?.displayName ?? "",
                   colorHex: person?.avatarColor ?? conversation?.avatarColor,
                   image: person.flatMap { model.avatars[$0.id] },
                   size: size)
        }
    }

    struct Single: View {
        var name: String
        var colorHex: String?
        var image: Data?
        var size: CGFloat
        /// One letter, for the half-hidden faces of a group pair.
        var compact = false

        var body: some View {
            ZStack {
                if let image, let nsImage = NSImage(data: image) {
                    Image(nsImage: nsImage)
                        .resizable()
                        .scaledToFill()
                } else {
                    let color = Theme.avatarColor(hex: colorHex, seed: name)
                    LinearGradient(colors: [color.opacity(0.85), color], startPoint: .top, endPoint: .bottom)
                    let initials = compact ? String(RelayFormat.initials(name).prefix(1)) : RelayFormat.initials(name)
                    if initials.isEmpty {
                        Image(systemName: "person.fill")
                            .font(.system(size: size * 0.48, weight: .medium))
                            .foregroundStyle(.white.opacity(0.95))
                    } else {
                        Text(initials)
                            .font(.system(size: size * (initials.count > 1 ? 0.38 : 0.44), weight: .semibold, design: .rounded))
                            .foregroundStyle(.white)
                    }
                }
            }
            .frame(width: size, height: size)
            .clipShape(Circle())
            .overlay(Circle().strokeBorder(.primary.opacity(0.06), lineWidth: 0.5))
            .accessibilityHidden(true)
        }
    }

    private struct GroupAvatar: View {
        @Environment(RelayModel.self) private var model
        var conversation: Conversation
        var size: CGFloat

        var body: some View {
            let people = Array(conversation.others.prefix(2))
            let small = size * 0.68
            ZStack {
                if people.count < 2 {
                    Single(name: conversation.displayName, colorHex: conversation.avatarColor, image: nil, size: size)
                } else {
                    Single(name: people[1].displayName, colorHex: people[1].avatarColor,
                           image: model.avatars[people[1].id], size: small, compact: true)
                        .offset(x: (size - small) / 2, y: -(size - small) / 2)
                    Single(name: people[0].displayName, colorHex: people[0].avatarColor,
                           image: model.avatars[people[0].id], size: small, compact: true)
                        .overlay(Circle().strokeBorder(Color(nsColor: .windowBackgroundColor), lineWidth: 1.5))
                        .offset(x: -(size - small) / 2, y: (size - small) / 2)
                }
            }
            .frame(width: size, height: size)
        }
    }
}
