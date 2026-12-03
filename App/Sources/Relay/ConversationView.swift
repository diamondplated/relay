import RelayCore
import SwiftUI
import UniformTypeIdentifiers

struct ConversationView: View {
    @Environment(RelayModel.self) private var model
    var conversation: Conversation
    @State private var showingInfo = false
    @State private var dropTargeted = false
    @State private var viewer: ViewerItem?
    @State private var paneWidth: CGFloat = 640
    @State private var paneHeight: CGFloat = 400

    var body: some View {
        let thread = model.thread(conversation.id)
        let rows = MessageLayout.rows(for: thread.messages, isGroup: conversation.isGroup)

        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        olderLoader(thread)
                        ForEach(rows) { row in
                            MessageRowView(row: row, conversation: conversation, onOpenMedia: { viewer = $0 })
                                .id(row.id)
                        }
                        if model.isTyping(conversation.id) {
                            TypingBubble(indented: conversation.isGroup)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.top, Theme.groupSpacing)
                                .id("typing")
                                .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .bottomLeading)))
                        }
                        Color.clear.frame(height: Theme.unit).id("bottom")
                    }
                    .padding(.horizontal, Theme.gutter)
                    .padding(.top, Theme.avatarGap)
                    .padding(.bottom, Theme.avatarGap)
                    // A short thread still fills the pane, sitting at the bottom,
                    // so the toolbar's edge effect has content under it.
                    .frame(minHeight: paneHeight, alignment: .bottom)
                    .animation(.smooth(duration: 0.2), value: model.isTyping(conversation.id))
                }
                .defaultScrollAnchor(.bottom)
                .onGeometryChange(for: CGSize.self) { $0.size } action: { paneWidth = $0.width; paneHeight = $0.height }
                .environment(\.bubbleMaxWidth, bubbleMaxWidth)
                .overlay {
                    if thread.messages.isEmpty {
                        if thread.loadFailed && !thread.loading {
                            VStack(spacing: Theme.avatarGap) {
                                Text("Couldn't load messages")
                                    .foregroundStyle(.secondary)
                                Button("Try Again") { model.retryLoad(conversation.id) }
                            }
                        } else if thread.loading || !thread.loadedOnce {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("No messages yet")
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
                .onChange(of: thread.messages.last?.id) { _, _ in
                    withAnimation(.smooth(duration: 0.25)) { proxy.scrollTo("bottom", anchor: .bottom) }
                }
                .onChange(of: model.isTyping(conversation.id)) { _, typing in
                    if typing { withAnimation(.smooth(duration: 0.25)) { proxy.scrollTo("bottom", anchor: .bottom) } }
                }
            }

            ComposerView(conversation: conversation)
        }
        .background(.background)
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: Theme.mediaRadius, style: .continuous)
                    .strokeBorder(Theme.accent, style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                    .background(Theme.accent.opacity(0.06), in: RoundedRectangle(cornerRadius: Theme.mediaRadius, style: .continuous))
                    .padding(Theme.avatarGap)
                    .overlay(Label("Drop to attach", systemImage: "paperclip").font(.headline).foregroundStyle(Theme.accent))
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL, .image], isTargeted: $dropTargeted) { providers in
            AttachmentLoader.load(providers) { attachment in
                model.pendingAttachments[conversation.id, default: []].append(attachment)
            }
            return true
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                ConversationHeader(conversation: conversation)
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showingInfo.toggle()
                } label: {
                    Label("Details", systemImage: "info.circle")
                }
                .help("Details")
                .popover(isPresented: $showingInfo, arrowEdge: .bottom) {
                    ConversationInfoView(conversation: conversation)
                }
            }
        }
        .sheet(item: $viewer) { item in
            MediaViewer(item: item)
        }
    }

    /// Bubbles never run wider than about seven tenths of the pane, nor past a
    /// comfortable reading width on a big window.
    private var bubbleMaxWidth: CGFloat {
        let usable = paneWidth - Theme.gutter * 2 - (conversation.isGroup ? Theme.bubbleAvatar + Theme.avatarGap : 0)
        return max(160, min(Theme.bubbleMaxWidth, usable * Theme.bubbleWidthFraction))
    }

    @ViewBuilder
    private func olderLoader(_ thread: ChatThread) -> some View {
        if thread.hasMore && thread.loadedOnce {
            HStack {
                if thread.loading {
                    ProgressView().controlSize(.small)
                } else {
                    Color.clear
                }
            }
            .frame(height: 28)
            .frame(maxWidth: .infinity)
            .onAppear { model.loadOlderMessages(conversation.id) }
        }
    }
}

struct ConversationHeader: View {
    var conversation: Conversation

    var body: some View {
        HStack(spacing: Theme.avatarGap + 2) {
            AvatarView(conversation: conversation, size: Theme.headerAvatar)
            VStack(alignment: .leading, spacing: 0) {
                Text(conversation.displayName)
                    .font(.headline)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.leading, Theme.unit)
        .padding(.trailing, Theme.avatarGap)
        .fixedSize()
    }

    private var subtitle: String {
        let kind = conversation.isRCS ? "RCS chat" : "Text message"
        if conversation.isGroup {
            return "\(conversation.others.count + 1) people · \(kind)"
        }
        if let number = conversation.others.first?.number, !number.isEmpty, number != conversation.displayName {
            return "\(number) · \(kind)"
        }
        return kind
    }
}

private struct TypingBubble: View {
    var indented: Bool
    @State private var phase = 0.0

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<3) { index in
                Circle()
                    .fill(.secondary)
                    .frame(width: 7, height: 7)
                    .opacity(dotOpacity(index))
            }
        }
        .padding(.horizontal, Theme.bubbleHPadding + 2)
        .padding(.vertical, Theme.bubbleVPadding + 4)
        .background(Theme.incoming, in: BubbleShape(fromMe: false, position: .single))
        .padding(.leading, indented ? Theme.bubbleAvatar + Theme.avatarGap : 0)
        .onAppear {
            withAnimation(.linear(duration: 1.2).repeatForever(autoreverses: false)) { phase = 1 }
        }
        .accessibilityLabel("Typing")
    }

    private func dotOpacity(_ index: Int) -> Double {
        let offset = (phase * 3 - Double(index)).truncatingRemainder(dividingBy: 3)
        return offset >= 0 && offset < 1 ? 0.9 : 0.35
    }
}

struct ConversationInfoView: View {
    @Environment(RelayModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var conversation: Conversation
    @State private var name = ""
    @State private var confirmingDelete = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Theme.avatarGap + Theme.unit) {
                AvatarView(conversation: conversation, size: 48)
                VStack(alignment: .leading, spacing: 2) {
                    Text(conversation.displayName).font(.title3.weight(.semibold)).lineLimit(2)
                    Text(conversation.isRCS ? "RCS chat" : "Text message (SMS/MMS)")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            .padding(Theme.gutter)

            if conversation.isGroup && conversation.isRCS {
                HStack {
                    TextField("Group name", text: $name)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(rename)
                    Button("Rename", action: rename)
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || name == conversation.name)
                }
                .padding(.horizontal, Theme.gutter)
                .padding(.bottom, Theme.gutter - Theme.unit)
            }

            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(conversation.others) { person in
                        HStack(spacing: Theme.avatarGap + 2) {
                            AvatarView(participant: person, size: 32)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(person.displayName).lineLimit(1)
                                if !person.number.isEmpty && person.number != person.displayName {
                                    Text(person.number).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            if !person.number.isEmpty {
                                Button {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(person.e164 ?? person.number, forType: .string)
                                } label: {
                                    Image(systemName: "doc.on.doc")
                                }
                                .buttonStyle(.borderless)
                                .help("Copy number")
                            }
                        }
                        .padding(.horizontal, Theme.gutter)
                        .padding(.vertical, Theme.unit + 2)
                    }
                }
                .padding(.vertical, Theme.unit)
            }
            .frame(maxHeight: 240)
            Divider()

            VStack(alignment: .leading, spacing: 2) {
                action(conversation.muted ? "Unmute" : "Mute", symbol: conversation.muted ? "bell" : "bell.slash") {
                    Task { await model.update(conversation.id, action: conversation.muted ? "unmute" : "mute") }
                }
                action(conversation.folder == .archive ? "Move to Inbox" : "Archive",
                       symbol: conversation.folder == .archive ? "tray.and.arrow.up" : "archivebox") {
                    Task { await model.update(conversation.id, action: conversation.folder == .archive ? "unarchive" : "archive") }
                    dismiss()
                }
                if !conversation.isGroup {
                    action(conversation.folder == .spamBlocked ? "Unblock" : "Block & Report Spam",
                           symbol: "hand.raised") {
                        Task { await model.update(conversation.id, action: conversation.folder == .spamBlocked ? "unblock" : "spam") }
                        dismiss()
                    }
                }
                action("Delete Conversation…", symbol: "trash", role: .destructive) {
                    confirmingDelete = true
                }
            }
            .padding(Theme.avatarGap)
        }
        .frame(width: 320)
        .onAppear { name = conversation.name }
        .confirmationDialog("Delete this conversation?", isPresented: $confirmingDelete) {
            Button("Delete", role: .destructive) {
                Task { await model.update(conversation.id, action: "delete") }
                dismiss()
            }
        } message: {
            Text("It's deleted from your phone too. This can't be undone.")
        }
    }

    private func rename() {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        Task { await model.update(conversation.id, action: "rename", name: trimmed) }
    }

    private func action(_ title: String, symbol: String, role: ButtonRole? = nil, perform: @escaping () -> Void) -> some View {
        Button(role: role, action: perform) {
            Label(title, systemImage: symbol)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Theme.avatarGap)
                .padding(.vertical, Theme.unit + 2)
                .contentShape(Rectangle())
        }
        .buttonStyle(InfoActionStyle(destructive: role == .destructive))
    }
}

private struct InfoActionStyle: ButtonStyle {
    var destructive: Bool
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(destructive ? AnyShapeStyle(Theme.failed) : AnyShapeStyle(.primary))
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(.primary.opacity(configuration.isPressed ? 0.10 : (hovering ? 0.06 : 0)))
            )
            .onHover { hovering = $0 }
    }
}
