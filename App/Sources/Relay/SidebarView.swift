import RelayCore
import SwiftUI

struct SidebarView: View {
    @Environment(RelayModel.self) private var model
    @FocusState private var searchFocused: Bool
    @State private var pendingDelete: Conversation?

    var body: some View {
        @Bindable var model = model
        let conversations = model.visibleConversations
        let messageHits = model.messageSearchResults

        List(selection: $model.selectedConversationID) {
            if !model.searchText.isEmpty && !messageHits.isEmpty {
                Section("Conversations") { rows(conversations) }
                Section("Messages") {
                    ForEach(messageHits, id: \.1.id) { conversation, message in
                        SearchHitRow(conversation: conversation, message: message, query: model.searchText)
                            .tag(conversation.id)
                    }
                }
            } else {
                rows(conversations)
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .safeAreaInset(edge: .top, spacing: 0) {
            Picker("Folder", selection: $model.folder) {
                ForEach(Folder.allCases) { folder in
                    Text(folder.shortTitle).tag(folder)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, Theme.gutter - Theme.unit)
            .padding(.top, Theme.unit)
            .padding(.bottom, Theme.avatarGap)
        }
        .overlay {
            if conversations.isEmpty {
                emptyState
            }
        }
        .searchable(text: $model.searchText, placement: .sidebar, prompt: "Search")
        .searchFocused($searchFocused)
        .onReceive(NotificationCenter.default.publisher(for: .relayFind)) { _ in
            searchFocused = true
        }
        .confirmationDialog(
            "Delete this conversation?",
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            presenting: pendingDelete
        ) { conversation in
            Button("Delete", role: .destructive) {
                Task { await model.update(conversation.id, action: "delete") }
            }
        } message: { conversation in
            Text("This deletes the conversation with \(conversation.displayName) from your phone too. It can't be undone.")
        }
    }

    @ViewBuilder
    private func rows(_ conversations: [Conversation]) -> some View {
        ForEach(conversations) { conversation in
            ConversationRow(conversation: conversation, typing: model.isTyping(conversation.id))
                .tag(conversation.id)
                .listRowInsets(EdgeInsets(top: 0, leading: Theme.avatarGap, bottom: 0, trailing: Theme.avatarGap))
                .contextMenu { menu(for: conversation) }
                .swipeActions(edge: .trailing) {
                    Button {
                        Task { await model.update(conversation.id, action: conversation.folder == .archive ? "unarchive" : "archive") }
                    } label: {
                        Label(conversation.folder == .archive ? "Inbox" : "Archive",
                              systemImage: conversation.folder == .archive ? "tray.and.arrow.up" : "archivebox")
                    }
                    .tint(.indigo)
                }
        }
        // Older conversations come in a hundred at a time as the list reaches them.
        if model.searchText.isEmpty && model.hasMoreConversations(model.folder) {
            HStack {
                Spacer()
                ProgressView().controlSize(.small)
                Spacer()
            }
            .frame(height: 36)
            .selectionDisabled()
            .onAppear { model.loadFolder(model.folder, more: true) }
        }
    }

    @ViewBuilder
    private func menu(for conversation: Conversation) -> some View {
        if conversation.unread {
            Button("Mark as Read") { model.selectedConversationID = conversation.id }
        } else {
            Button("Mark as Unread") { model.markUnread(conversation.id) }
        }
        Button(conversation.muted ? "Unmute" : "Mute") {
            Task { await model.update(conversation.id, action: conversation.muted ? "unmute" : "mute") }
        }
        Divider()
        switch conversation.folder {
        case .inbox:
            Button("Archive") { Task { await model.update(conversation.id, action: "archive") } }
        case .archive:
            Button("Move to Inbox") { Task { await model.update(conversation.id, action: "unarchive") } }
        case .spamBlocked:
            Button("Not Spam") { Task { await model.update(conversation.id, action: "unblock") } }
        }
        if conversation.folder != .spamBlocked && !conversation.isGroup {
            Button("Block & Report Spam") { Task { await model.update(conversation.id, action: "spam") } }
        }
        Divider()
        Button("Delete…", role: .destructive) { pendingDelete = conversation }
    }

    @ViewBuilder private var emptyState: some View {
        if !model.searchText.isEmpty {
            ContentUnavailableView.search(text: model.searchText)
        } else if model.folderLoading.contains(model.folder) || model.phase == .connecting {
            ProgressView().controlSize(.small)
        } else if model.loadedFolders.contains(model.folder) {
            ContentUnavailableView(model.folder.emptyTitle, systemImage: model.folder.symbol)
        }
    }
}

extension Folder {
    var shortTitle: String {
        switch self {
        case .inbox: "Inbox"
        case .archive: "Archived"
        case .spamBlocked: "Spam"
        }
    }

    var emptyTitle: String {
        switch self {
        case .inbox: "No conversations"
        case .archive: "Nothing archived"
        case .spamBlocked: "No spam"
        }
    }
}

struct ConversationRow: View {
    var conversation: Conversation
    var typing: Bool

    var body: some View {
        HStack(alignment: .center, spacing: Theme.avatarGap + 2) {
            Circle()
                .fill(conversation.unread ? Theme.unreadDot : .clear)
                .frame(width: 8, height: 8)
                .accessibilityLabel(conversation.unread ? "Unread" : "")
            AvatarView(conversation: conversation, size: Theme.listAvatar)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: Theme.unit) {
                    Text(conversation.displayName)
                        .font(.body.weight(conversation.unread ? .semibold : .medium))
                        .lineLimit(1)
                    if conversation.muted {
                        Image(systemName: "bell.slash.fill")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    Spacer(minLength: Theme.unit)
                    Text(RelayFormat.listTimestamp(Date(timeIntervalSince1970: TimeInterval(conversation.timestamp) / 1000)))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(conversation.unread ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.secondary))
                }
                Group {
                    if typing {
                        Text("typing…")
                            .foregroundStyle(Theme.accent)
                    } else {
                        Text(RelayFormat.preview(conversation.latestMessage, isGroup: conversation.isGroup))
                            .foregroundStyle(conversation.unread ? .primary : .secondary)
                    }
                }
                .font(.callout)
                .lineLimit(2, reservesSpace: true)
            }
        }
        .padding(.vertical, Theme.rowPadding - 2)
        .contentShape(Rectangle())
    }
}

private struct SearchHitRow: View {
    var conversation: Conversation
    var message: Message
    var query: String

    var body: some View {
        HStack(alignment: .top, spacing: Theme.avatarGap + 2) {
            Color.clear.frame(width: 8, height: 8)
            AvatarView(conversation: conversation, size: Theme.listAvatar)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    Text(conversation.displayName)
                        .font(.body.weight(.medium))
                        .lineLimit(1)
                    Spacer(minLength: Theme.unit)
                    Text(RelayFormat.listTimestamp(message.date))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Text(highlighted)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, Theme.rowPadding - 2)
    }

    private var highlighted: AttributedString {
        var text = AttributedString(message.text.replacingOccurrences(of: "\n", with: " "))
        if let range = text.range(of: query, options: .caseInsensitive) {
            text[range].foregroundColor = .primary
            text[range].font = .callout.weight(.semibold)
        }
        return text
    }
}
