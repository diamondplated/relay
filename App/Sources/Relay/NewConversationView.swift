import RelayCore
import SwiftUI

/// Pick people from the phone's contacts or type numbers, then open (or create)
/// the conversation.
struct NewConversationView: View {
    @Environment(RelayModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var chosen: [Recipient] = []
    @State private var groupName = ""
    @State private var working = false
    @FocusState private var fieldFocused: Bool

    struct Recipient: Identifiable, Hashable {
        var id: String { number }
        var name: String
        var number: String
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("New Message").font(.headline)
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, Theme.gutter)
            .padding(.vertical, Theme.avatarGap + 2)
            Divider()

            HStack(alignment: .firstTextBaseline, spacing: Theme.avatarGap) {
                Text("To:").foregroundStyle(.secondary)
                FlowChips(chosen: $chosen)
                TextField(chosen.isEmpty ? "Name or phone number" : "", text: $query)
                    .textFieldStyle(.plain)
                    .focused($fieldFocused)
                    .onSubmit(addTyped)
                    .frame(minWidth: 120)
            }
            .padding(.horizontal, Theme.gutter)
            .padding(.vertical, Theme.avatarGap + 2)

            if chosen.count > 1 {
                TextField("Group name (optional)", text: $groupName)
                    .textFieldStyle(.roundedBorder)
                    .padding(.horizontal, Theme.gutter)
                    .padding(.bottom, Theme.avatarGap)
            }
            Divider()

            List {
                if let typed = typedRecipient {
                    Button { add(typed) } label: {
                        Label("Message \(typed.number)", systemImage: "number")
                    }
                    .buttonStyle(.plain)
                }
                if query.isEmpty && !model.topContacts.isEmpty {
                    Section("Frequent") { contactRows(model.topContacts) }
                }
                Section(query.isEmpty ? "Contacts" : "Results") { contactRows(filtered) }
            }
            .listStyle(.inset)
            .overlay {
                if model.contacts.isEmpty && model.topContacts.isEmpty && typedRecipient == nil {
                    VStack(spacing: Theme.avatarGap) {
                        ProgressView().controlSize(.small)
                        Text("Loading contacts from your phone…").foregroundStyle(.secondary)
                    }
                }
            }

            Divider()
            HStack {
                Text(chosen.isEmpty ? "Add one or more people" : chosen.count == 1 ? "1 person" : "\(chosen.count) people")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                if working { ProgressView().controlSize(.small) }
                Button("Start") { start() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(chosen.isEmpty && typedRecipient == nil || working)
            }
            .padding(Theme.gutter - Theme.unit)
        }
        .frame(width: 440, height: 520)
        .onAppear {
            fieldFocused = true
            if model.contacts.isEmpty { Task { await model.loadContacts() } }
        }
    }

    private var filtered: [Contact] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let digits = q.filter(\.isNumber)
        let all = model.contacts.filter { contact in !chosen.contains { $0.number == contact.number } }
        guard !q.isEmpty else { return all }
        return all.filter { contact in
            contact.name.lowercased().contains(q) || (!digits.isEmpty && contact.number.filter(\.isNumber).contains(digits))
        }
    }

    /// A typed phone number that isn't already a contact match.
    private var typedRecipient: Recipient? {
        let digits = query.filter { $0.isNumber || $0 == "+" }
        guard digits.filter(\.isNumber).count >= 3, query.allSatisfy({ $0.isNumber || " +-().".contains($0) }) else { return nil }
        return Recipient(name: query, number: digits)
    }

    @ViewBuilder
    private func contactRows(_ contacts: [Contact]) -> some View {
        ForEach(contacts) { contact in
            Button {
                add(Recipient(name: contact.name, number: contact.number))
            } label: {
                HStack(spacing: Theme.avatarGap + 2) {
                    AvatarView.Single(name: contact.name, colorHex: contact.avatarColor,
                                      image: contact.participantID.flatMap { model.avatars[$0] }, size: 30)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(contact.name.isEmpty ? contact.number : contact.name).lineLimit(1)
                        if !contact.name.isEmpty {
                            Text(contact.number).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.vertical, 2)
        }
    }

    private func add(_ recipient: Recipient) {
        if !chosen.contains(recipient) { chosen.append(recipient) }
        query = ""
        fieldFocused = true
    }

    private func addTyped() {
        if let typed = typedRecipient { add(typed) } else if let first = filtered.first {
            add(Recipient(name: first.name, number: first.number))
        } else if !chosen.isEmpty {
            start()
        }
    }

    private func start() {
        if let typed = typedRecipient { add(typed) }
        guard !chosen.isEmpty else { return }
        working = true
        let name = groupName.trimmingCharacters(in: .whitespaces)
        Task {
            let ok = await model.startConversation(numbers: chosen.map(\.number), groupName: name.isEmpty ? nil : name)
            working = false
            if ok { dismiss() }
        }
    }
}

private struct FlowChips: View {
    @Binding var chosen: [NewConversationView.Recipient]

    var body: some View {
        if !chosen.isEmpty {
            HStack(spacing: Theme.unit) {
                ForEach(chosen) { recipient in
                    HStack(spacing: 3) {
                        Text(recipient.name.isEmpty ? recipient.number : recipient.name)
                            .lineLimit(1)
                        Button {
                            chosen.removeAll { $0 == recipient }
                        } label: {
                            Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                        }
                        .buttonStyle(.plain)
                    }
                    .font(.callout)
                    .foregroundStyle(Theme.accent)
                    .padding(.horizontal, Theme.avatarGap)
                    .padding(.vertical, 3)
                    .background(Theme.accent.opacity(0.12), in: Capsule())
                }
            }
            .fixedSize()
        }
    }
}
