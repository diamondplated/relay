import RelayCore
import SwiftUI
import UniformTypeIdentifiers

struct ComposerView: View {
    @Environment(RelayModel.self) private var model
    var conversation: Conversation
    @FocusState private var focused: Bool
    @State private var importing = false
    @AppStorage(Preferences.enterToSend) private var enterToSend = true

    var body: some View {
        @Bindable var model = model
        let attachments = model.pendingAttachments[conversation.id] ?? []
        let draft = model.drafts[conversation.id] ?? ""
        let canSend = !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty

        VStack(spacing: 0) {
            if let reply = model.replyTargets[conversation.id] {
                replyBar(reply)
            }
            if !attachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: Theme.avatarGap) {
                        ForEach(attachments) { attachment in
                            AttachmentThumb(attachment: attachment) {
                                model.pendingAttachments[conversation.id]?.removeAll { $0.id == attachment.id }
                            }
                        }
                    }
                    .padding(.horizontal, Theme.gutter)
                    .padding(.top, Theme.avatarGap + 2)
                }
            }
            HStack(alignment: .bottom, spacing: Theme.avatarGap) {
                Button {
                    importing = true
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(width: Theme.sendButton, height: Theme.sendButton)
                        .background(.primary.opacity(0.07), in: Circle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Attach a file")
                .padding(.bottom, (Theme.composerMinHeight - Theme.sendButton) / 2)
                .disabled(conversation.readOnly)

                HStack(alignment: .bottom, spacing: Theme.unit) {
                    TextField(placeholder, text: binding, axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(.system(size: 14))
                        .lineLimit(1...8)
                        .focused($focused)
                        .focusEffectDisabled()
                        .padding(.vertical, (Theme.composerMinHeight - 18) / 2)
                        .padding(.leading, Theme.bubbleHPadding + 2)
                        .onKeyPress(.return, phases: .down) { press in
                            let wantsNewline = press.modifiers.contains(.shift) || press.modifiers.contains(.option)
                            if enterToSend != wantsNewline {
                                if canSend { model.send(in: conversation.id) }
                                return .handled
                            }
                            return .ignored
                        }
                        .onPasteCommand(of: [.fileURL, .image, .png, .tiff]) { providers in
                            AttachmentLoader.load(providers) { model.pendingAttachments[conversation.id, default: []].append($0) }
                        }
                    Button {
                        model.send(in: conversation.id)
                    } label: {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: Theme.sendButton - 2, height: Theme.sendButton - 2)
                            .background(canSend ? AnyShapeStyle(sendColor) : AnyShapeStyle(Color.secondary.opacity(0.35)), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSend)
                    .help(conversation.isRCS ? "Send chat message" : "Send text message")
                    .padding(.trailing, (Theme.composerMinHeight - Theme.sendButton + 2) / 2)
                    .padding(.bottom, (Theme.composerMinHeight - Theme.sendButton + 2) / 2)
                    .animation(.smooth(duration: 0.15), value: canSend)
                }
                .frame(minHeight: Theme.composerMinHeight)
                .background(.background, in: RoundedRectangle(cornerRadius: Theme.composerRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.composerRadius, style: .continuous)
                        .strokeBorder(focused ? Theme.accent.opacity(0.5) : .primary.opacity(0.12), lineWidth: 1)
                )
                .animation(.smooth(duration: 0.15), value: focused)
            }
            .padding(.horizontal, Theme.gutter)
            .padding(.vertical, Theme.gutter - Theme.unit)
        }
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
        .disabled(conversation.readOnly)
        .overlay {
            if conversation.readOnly {
                Text("You can't reply to this conversation.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.bar)
            }
        }
        .onAppear { focused = true }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            for url in urls {
                if let attachment = AttachmentLoader.attachment(from: url) {
                    model.pendingAttachments[conversation.id, default: []].append(attachment)
                }
            }
        }
    }

    private var binding: Binding<String> {
        Binding(
            get: { model.drafts[conversation.id] ?? "" },
            set: { value in
                model.drafts[conversation.id] = value
                model.userTyped(in: conversation.id)
            })
    }

    private var placeholder: String {
        conversation.isRCS ? "RCS message" : "Text message"
    }

    private var sendColor: LinearGradient {
        conversation.isRCS ? Theme.outgoingRCS : Theme.outgoingSMS
    }

    private func replyBar(_ reply: Message) -> some View {
        HStack(spacing: Theme.avatarGap) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(Theme.accent)
                .frame(width: 3, height: 28)
            VStack(alignment: .leading, spacing: 0) {
                Text(reply.fromMe ? "Replying to yourself" : "Replying to \(conversation.participant(reply.participantID)?.shortName ?? "message")")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.accent)
                Text(reply.hasText ? reply.text : "Attachment")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Button {
                model.replyTargets[conversation.id] = nil
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.tertiary)
            }
            .buttonStyle(.plain)
            .help("Cancel reply")
        }
        .padding(.horizontal, Theme.gutter + 2)
        .padding(.top, Theme.avatarGap + 2)
    }
}

private struct AttachmentThumb: View {
    var attachment: OutgoingAttachment
    var onRemove: () -> Void

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Group {
                if attachment.isImage, let image = NSImage(data: attachment.data) {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    VStack(spacing: 4) {
                        Image(systemName: "doc").font(.title2)
                        Text(attachment.name).font(.caption2).lineLimit(2).multilineTextAlignment(.center)
                    }
                    .padding(6)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.quaternary)
                }
            }
            .frame(width: 64, height: 64)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.primary.opacity(0.1), lineWidth: 0.5))

            Button(action: onRemove) {
                Image(systemName: "xmark.circle.fill")
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, .black.opacity(0.6))
                    .font(.system(size: 16))
            }
            .buttonStyle(.plain)
            .offset(x: 5, y: -5)
            .help("Remove")
        }
        .padding(.top, 5)
        .padding(.trailing, 5)
    }
}
