import Foundation
import RelayCore

/// Made-up people and messages for `--demo`, so the layout can be looked at and
/// screenshotted without a phone. Nothing here is real.
enum SampleData {
    @MainActor
    static func load(into model: RelayModel) {
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let minute: Int64 = 60_000
        let me = Participant(id: "me", name: "Me", isMe: true)
        let maya = Participant(id: "p1", name: "Maya Fernández", firstName: "Maya", number: "(816) 555-0142", avatarColor: "#E0724E")
        let theo = Participant(id: "p2", name: "Theo Park", firstName: "Theo", number: "(913) 555-0187", avatarColor: "#4F7FE8")
        let june = Participant(id: "p3", name: "June Okafor", firstName: "June", number: "(816) 555-0110", avatarColor: "#3FA66B")
        let sam = Participant(id: "p4", name: "Sam Whitlock", firstName: "Sam", number: "(785) 555-0133", avatarColor: "#9A63D8")
        let pharmacy = Participant(id: "p5", name: "", number: "55512", avatarColor: "#7C8794")
        let dad = Participant(id: "p6", name: "Dad", number: "(913) 555-0101", avatarColor: "#D9A13B")

        func latest(_ text: String, fromMe: Bool = false, at: Int64, sender: String? = nil, media: Bool = false) -> LatestMessage {
            LatestMessage(id: UUID().uuidString, text: text, fromMe: fromMe, timestamp: at,
                          status: fromMe ? .read : .received, hasMedia: media, senderName: sender)
        }

        let conversations = [
            Conversation(id: "c1", name: "Maya Fernández", isRCS: true, unread: false, timestamp: now - 2 * minute,
                         latestMessage: latest("Perfect, see you at 7 🎉", fromMe: true, at: now - 2 * minute),
                         participants: [me, maya], selfParticipantID: "me"),
            Conversation(id: "c2", name: "Saturday hike", isGroup: true, isRCS: true, unread: true, timestamp: now - 18 * minute,
                         latestMessage: latest("I'll bring the good trail mix", at: now - 18 * minute, sender: "June"),
                         participants: [me, theo, june, sam], selfParticipantID: "me"),
            Conversation(id: "c3", name: "Dad", isRCS: false, unread: true, timestamp: now - 95 * minute,
                         latestMessage: latest("Call me when you get a sec", at: now - 95 * minute),
                         participants: [me, dad], selfParticipantID: "me"),
            Conversation(id: "c4", name: "Theo Park", isRCS: true, timestamp: now - 26 * 60 * minute,
                         latestMessage: latest("Photo", at: now - 26 * 60 * minute, media: true),
                         participants: [me, theo], selfParticipantID: "me"),
            Conversation(id: "c5", name: "", isRCS: false, timestamp: now - 3 * 24 * 60 * minute, muted: true,
                         latestMessage: latest("Your prescription is ready for pickup at the counter.", at: now - 3 * 24 * 60 * minute),
                         participants: [me, pharmacy], selfParticipantID: "me"),
            Conversation(id: "c6", name: "Sam Whitlock", isRCS: true, timestamp: now - 9 * 24 * 60 * minute,
                         latestMessage: latest("Haha fair enough", fromMe: true, at: now - 9 * 24 * 60 * minute),
                         participants: [me, sam], selfParticipantID: "me"),
        ]

        func msg(_ id: String, _ text: String, from: Participant, at: Int64, status: MessageStatus? = nil,
                 reactions: [Reaction] = [], replyTo: String? = nil, conversation: String = "c1") -> Message {
            Message(id: id, conversationID: conversation, participantID: from.id, fromMe: from.isMe, timestamp: at,
                    status: status ?? (from.isMe ? .delivered : .received), text: text,
                    reactions: reactions, replyToID: replyTo, isRCS: true)
        }

        let yesterday = now - 22 * 60 * minute
        let mayaThread = [
            msg("m1", "Are we still on for dinner this week?", from: maya, at: yesterday),
            msg("m2", "Yes! Thursday works best for me", from: me, at: yesterday + 4 * minute),
            msg("m3", "Thursday it is. That new place on 39th?", from: maya, at: yesterday + 6 * minute),
            msg("m4", "The one with the wood-fired oven", from: maya, at: yesterday + 6 * minute + 20_000),
            msg("m5", "That's the one. I've heard the bread alone is worth it", from: me, at: yesterday + 9 * minute,
                reactions: [Reaction(emoji: "😂", participantIDs: ["p1"], mine: false)]),
            msg("m6", "Booked a table for two at 7 on Thursday. They only had the patio left, hope that's ok — it's supposed to be warm.",
                from: maya, at: now - 14 * minute),
            msg("m7", "Patio is great", from: me, at: now - 4 * minute, replyTo: "m6"),
            msg("m8", "Perfect, see you at 7 🎉", from: me, at: now - 2 * minute, status: .read,
                reactions: [Reaction(emoji: "❤️", participantIDs: ["p1"], mine: false)]),
        ]
        let groupThread = [
            msg("g1", "Weather looks clear for Saturday", from: theo, at: now - 60 * minute, conversation: "c2"),
            msg("g2", "Trailhead at 8?", from: theo, at: now - 59 * minute, conversation: "c2"),
            msg("g3", "8 is early but I'm in", from: sam, at: now - 40 * minute, conversation: "c2"),
            msg("g4", "I can drive, room for three", from: me, at: now - 30 * minute, conversation: "c2"),
            msg("g5", "Yes please", from: june, at: now - 20 * minute,
                reactions: [Reaction(emoji: "👍", participantIDs: ["p2", "p4"], mine: false)], conversation: "c2"),
            msg("g6", "I'll bring the good trail mix", from: june, at: now - 18 * minute, conversation: "c2"),
        ]

        var selected: String? = "c1"
        if let arg = CommandLine.arguments.first(where: { $0.hasPrefix("--demo-select=") }) {
            let id = String(arg.dropFirst("--demo-select=".count))
            selected = id == "none" ? nil : id
        }
        model.loadSample(conversations, threads: ["c1": mayaThread, "c2": groupThread], selected: selected)
        // The welcome screens, with a made-up code that pairs with nothing.
        if CommandLine.arguments.contains("--demo-welcome") {
            model.setPhaseForPreview(.signedOut)
        }
        if CommandLine.arguments.contains("--demo-qr") {
            model.setPhaseForPreview(.scanning(code: "relay demo code: this pairs with nothing"))
        }
        if CommandLine.arguments.contains("--demo-group") {
            model.loadSample([], threads: [:], selected: "c2")
            model.setTypingForPreview("c2")
        }
    }
}
