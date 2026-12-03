import RelayCore
import SwiftUI

struct MainView: View {
    @Environment(RelayModel.self) private var model
    @State private var showingNewMessage = false
    @State private var columns: NavigationSplitViewVisibility = .all

    var body: some View {
        @Bindable var model = model
        NavigationSplitView(columnVisibility: $columns) {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 260, ideal: 300, max: 380)
        } detail: {
            VStack(spacing: 0) {
                StatusBanner()
                if let conversation = model.selectedConversation {
                    ConversationView(conversation: conversation)
                        .id(conversation.id)
                } else if model.phase == .connecting {
                    ConnectingView()
                } else {
                    EmptySelectionView()
                }
            }
            .navigationTitle("")
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showingNewMessage = true
                } label: {
                    Label("New Message", systemImage: "square.and.pencil")
                }
                .help("New Message (⌘N)")
                .disabled(model.phase != .ready)
            }
        }
        .sheet(isPresented: $showingNewMessage) {
            NewConversationView()
        }
        .onReceive(NotificationCenter.default.publisher(for: .relayNewMessage)) { _ in
            if model.phase == .ready { showingNewMessage = true }
        }
    }
}

private struct ConnectingView: View {
    var body: some View {
        VStack(spacing: Theme.gutter - Theme.unit) {
            ProgressView().controlSize(.regular)
            Text("Connecting to your phone…")
                .font(.headline)
            Text("Keep it on and online. The first sync can take a moment.")
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct EmptySelectionView: View {
    var body: some View {
        VStack(spacing: Theme.avatarGap) {
            Image(systemName: "bubble.left.and.bubble.right")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(.tertiary)
                .frame(height: 48)
            Text("Pick a conversation")
                .font(.title3.weight(.semibold))
                .foregroundStyle(.secondary)
            Text("or start a new one with ⌘N")
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
