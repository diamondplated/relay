import RelayCore
import SwiftUI

/// Tapbacks offered in the menu and hover bar: Google Messages' own set.
let quickReactions = ["👍", "❤️", "😂", "😮", "😢", "👎"]

struct MessageRowView: View {
    @Environment(RelayModel.self) private var model
    @Environment(\.bubbleMaxWidth) private var maxWidth
    var row: MessageRow
    var conversation: Conversation
    var onOpenMedia: (ViewerItem) -> Void
    @State private var hovering = false
    @State private var showingReactions = false

    private var message: Message { row.message }
    private var showsAvatarColumn: Bool { conversation.isGroup && !message.fromMe }

    var body: some View {
        VStack(spacing: 0) {
            if let separator = row.daySeparator {
                Text(RelayFormat.daySeparator(separator))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.top, Theme.gutter + Theme.unit)
                    .padding(.bottom, Theme.avatarGap)
                    .frame(maxWidth: .infinity)
            }
            if message.isSystem {
                Text(message.text)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.vertical, Theme.avatarGap)
                    .frame(maxWidth: .infinity)
            } else {
                bubbleRow
                    .padding(.top, row.daySeparator != nil ? 0 : (row.position.startsGroup ? Theme.groupSpacing : Theme.runSpacing))
            }
        }
    }

    private var bubbleRow: some View {
        HStack(alignment: .bottom, spacing: Theme.avatarGap) {
            if message.fromMe { Spacer(minLength: Theme.gutter * 3) }
            if showsAvatarColumn {
                Group {
                    if row.position.hasTail {
                        AvatarView(participant: conversation.participant(message.participantID), size: Theme.bubbleAvatar)
                    } else {
                        Color.clear
                    }
                }
                .frame(width: Theme.bubbleAvatar, height: Theme.bubbleAvatar)
                .padding(.bottom, message.reactions.isEmpty ? 0 : Theme.gutter)
            }
            if message.fromMe && hovering { hoverBar }
            if message.status == .failed {
                Button {
                    model.retry(message)
                } label: {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(Theme.failed)
                }
                .buttonStyle(.plain)
                .help("Not delivered. Click to send again.")
                .padding(.bottom, Theme.unit)
            }
            column
            if !message.fromMe && hovering { hoverBar }
            if !message.fromMe { Spacer(minLength: Theme.gutter * 3) }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .contextMenu { contextMenu }
    }

    private var column: some View {
        VStack(alignment: message.fromMe ? .trailing : .leading, spacing: Theme.runSpacing) {
            if row.showsSender, let sender = conversation.participant(message.participantID) {
                Text(sender.shortName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, Theme.bubbleHPadding)
                    .padding(.bottom, 1)
            }
            if let replyID = message.replyToID {
                BoundedWidth(limit: maxWidth) {
                    ReplyQuote(original: model.message(replyID, in: conversation.id), conversation: conversation, fromMe: message.fromMe)
                }
            }
            ForEach(message.media) { part in
                MediaPartView(part: part, message: message, maxWidth: min(maxWidth, Theme.mediaMaxSide), onOpen: onOpenMedia)
            }
            if message.hasText || (message.media.isEmpty && message.subject != nil) {
                BoundedWidth(limit: maxWidth) {
                    TextBubble(message: message, position: message.media.isEmpty ? row.position : .last,
                               isRCS: conversation.isRCS || message.isRCS)
                }
            }
            if message.media.isEmpty && !message.hasText && message.subject == nil {
                TextBubble(message: message, position: row.position, isRCS: conversation.isRCS, placeholder: "Empty message")
            }
        }
        .overlay(alignment: message.fromMe ? .bottomLeading : .bottomTrailing) {
            if !message.reactions.isEmpty {
                ReactionPill(reactions: message.reactions)
                    .offset(x: message.fromMe ? -Theme.avatarGap : Theme.avatarGap, y: Theme.gutter - 6)
                    .onTapGesture { showingReactions = true }
                    .popover(isPresented: $showingReactions) {
                        ReactionDetails(reactions: message.reactions, conversation: conversation)
                    }
            }
        }
        .padding(.bottom, message.reactions.isEmpty ? 0 : Theme.gutter)
        .overlay(alignment: message.fromMe ? .bottomTrailing : .bottomLeading) {
            statusLine
        }
        .padding(.bottom, statusText == nil ? 0 : Theme.gutter)
    }

    private var statusText: String? {
        if message.status == .failed { return message.statusDetail.map { "Not delivered · \($0)" } ?? "Not delivered" }
        guard row.showsStatus else { return nil }
        switch message.status {
        case .sending: return "Sending…"
        case .sent: return "Sent"
        case .delivered: return "Delivered"
        case .read: return "Read"
        default: return nil
        }
    }

    @ViewBuilder private var statusLine: some View {
        if let statusText {
            Text(statusText)
                .font(.caption2.weight(.medium))
                .foregroundStyle(message.status == .failed ? AnyShapeStyle(Theme.failed) : AnyShapeStyle(.secondary))
                .lineLimit(1)
                .padding(.horizontal, Theme.unit)
                .offset(y: Theme.gutter)
                .transition(.opacity)
        }
    }

    private var hoverBar: some View {
        HStack(spacing: 0) {
            Menu {
                ForEach(quickReactions, id: \.self) { emoji in
                    Button(emoji) { model.react(emoji, to: message) }
                }
            } label: {
                Image(systemName: "face.smiling")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(width: 26, height: 24)
            .help("React")
            .disabled(message.id.hasPrefix("tmp_"))
            Button {
                model.replyTargets[conversation.id] = message
            } label: {
                Image(systemName: "arrowshape.turn.up.left")
                    .frame(width: 26, height: 24)
            }
            .buttonStyle(.borderless)
            .help("Reply")
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 2)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.primary.opacity(0.08), lineWidth: 0.5))
        .padding(.bottom, Theme.unit)
        .transition(.opacity)
    }

    @ViewBuilder private var contextMenu: some View {
        Menu("React") {
            ForEach(quickReactions, id: \.self) { emoji in
                Button(emoji) { model.react(emoji, to: message) }
            }
        }
        .disabled(message.id.hasPrefix("tmp_"))
        Button("Reply") { model.replyTargets[conversation.id] = message }
        if message.hasText {
            Button("Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(message.text, forType: .string)
            }
        }
        if !message.media.isEmpty {
            Button("Save Attachment…") {
                Task { await saveMedia(message.media, model: model) }
            }
        }
        if message.status == .failed {
            Button("Send Again") { model.retry(message) }
        }
        Divider()
        Button("Delete", role: .destructive) { model.delete(message) }
    }
}

struct TextBubble: View {
    var message: Message
    var position: MessageRow.Position
    var isRCS: Bool
    var placeholder: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let subject = message.subject, !subject.isEmpty {
                Text(subject).font(.system(size: 14, weight: .semibold))
            }
            if let placeholder {
                Text(placeholder).italic().opacity(0.7)
            } else if message.hasText {
                Text(linkified)
                    .textSelection(.enabled)
            }
        }
        .font(.system(size: 14))
        .lineSpacing(1.5)
        .foregroundStyle(message.fromMe ? .white : .primary)
        .tint(message.fromMe ? .white : Theme.accent)
        .padding(.horizontal, Theme.bubbleHPadding)
        .padding(.vertical, Theme.bubbleVPadding)
        .background(background, in: BubbleShape(fromMe: message.fromMe, position: position))
        .opacity(message.status == .sending ? 0.75 : 1)
    }

    private var background: AnyShapeStyle {
        if !message.fromMe { return AnyShapeStyle(Theme.incoming) }
        if message.status == .failed { return AnyShapeStyle(Color.gray.opacity(0.8)) }
        return isRCS ? AnyShapeStyle(Theme.outgoingRCS) : AnyShapeStyle(Theme.outgoingSMS)
    }

    /// Links, phone numbers and addresses become clickable, underlined in the bubble's own colour.
    private var linkified: AttributedString {
        var attributed = AttributedString(message.text)
        guard let detector = Self.detector else { return attributed }
        let text = message.text
        for match in detector.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text),
                  let attributedRange = Range(range, in: attributed) else { continue }
            var url = match.url
            if url == nil, let phone = match.phoneNumber {
                url = URL(string: "tel:" + phone.filter { $0.isNumber || $0 == "+" })
            }
            guard let url, ["http", "https", "mailto", "tel"].contains(url.scheme?.lowercased() ?? "") else { continue }
            attributed[attributedRange].link = url
            attributed[attributedRange].underlineStyle = .single
        }
        return attributed
    }

    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue
                                                      | NSTextCheckingResult.CheckingType.phoneNumber.rawValue)
}

private struct ReplyQuote: View {
    var original: Message?
    var conversation: Conversation
    var fromMe: Bool

    var body: some View {
        HStack(spacing: Theme.avatarGap) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(Theme.accent.opacity(0.7))
                .frame(width: 3)
            VStack(alignment: .leading, spacing: 1) {
                Text(author)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(snippet)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .padding(.horizontal, Theme.bubbleHPadding - 2)
        .padding(.vertical, Theme.unit + 2)
        .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .fixedSize(horizontal: false, vertical: true)
    }

    private var author: String {
        guard let original else { return "Reply" }
        if original.fromMe { return "You" }
        return conversation.participant(original.participantID)?.shortName ?? "Reply"
    }

    private var snippet: String {
        guard let original else { return "Original message not loaded" }
        if original.hasText { return original.text }
        return original.media.isEmpty ? "Message" : "Attachment"
    }
}

struct ReactionPill: View {
    var reactions: [Reaction]

    var body: some View {
        let total = reactions.reduce(0) { $0 + max($1.participantIDs.count, 1) }
        HStack(spacing: 2) {
            ForEach(reactions.prefix(3), id: \.emoji) { reaction in
                Text(reaction.emoji).font(.system(size: 13))
            }
            if total > 1 {
                Text("\(total)")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.leading, 1)
            }
        }
        .padding(.horizontal, 7)
        .frame(height: 22)
        .background(.background, in: Capsule())
        .overlay(Capsule().strokeBorder(reactions.contains(where: \.mine) ? Theme.accent.opacity(0.6) : .primary.opacity(0.12), lineWidth: 1))
        .shadow(color: .black.opacity(0.08), radius: 2, y: 1)
    }
}

private struct ReactionDetails: View {
    var reactions: [Reaction]
    var conversation: Conversation

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.avatarGap) {
            ForEach(reactions, id: \.emoji) { reaction in
                HStack(alignment: .firstTextBaseline, spacing: Theme.avatarGap) {
                    Text(reaction.emoji).font(.title3)
                    Text(names(reaction)).foregroundStyle(.secondary)
                }
            }
        }
        .padding(Theme.gutter - Theme.unit)
        .frame(minWidth: 180, alignment: .leading)
    }

    private func names(_ reaction: Reaction) -> String {
        let names = reaction.participantIDs.map { id -> String in
            if let person = conversation.participant(id) { return person.isMe ? "You" : person.shortName }
            return "Someone"
        }
        if names.isEmpty { return reaction.mine ? "You" : "Someone" }
        return ListFormatter.localizedString(byJoining: names)
    }
}

// MARK: - Bubble width

/// Caps a view's width without stretching it: short text keeps a short
/// bubble, long text wraps at the limit. (A max-width frame would stretch every
/// bubble to the limit and push reactions and status off the bubble's edge.)
struct BoundedWidth: Layout {
    var limit: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let width = min(proposal.width ?? limit, limit)
        return child.sizeThatFits(ProposedViewSize(width: width, height: nil))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }
}

private struct BubbleMaxWidthKey: EnvironmentKey {
    static let defaultValue: CGFloat = Theme.bubbleMaxWidth
}

extension EnvironmentValues {
    var bubbleMaxWidth: CGFloat {
        get { self[BubbleMaxWidthKey.self] }
        set { self[BubbleMaxWidthKey.self] = newValue }
    }
}
