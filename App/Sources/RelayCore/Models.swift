import Foundation

// The types the helper sends (docs/PROTOCOL.md "Types"). Every field the phone
// may leave out is optional, and decoding never fails on an unknown or missing
// optional field: a message we can half-read beats a conversation that won't open.

public enum Folder: String, Codable, CaseIterable, Sendable, Identifiable {
    case inbox
    case archive
    case spamBlocked = "spam_blocked"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .inbox: "Messages"
        case .archive: "Archived"
        case .spamBlocked: "Spam & Blocked"
        }
    }

    public var symbol: String {
        switch self {
        case .inbox: "bubble.left.and.bubble.right"
        case .archive: "archivebox"
        case .spamBlocked: "hand.raised"
        }
    }
}

public struct Participant: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var firstName: String?
    public var number: String
    public var e164: String?
    public var isMe: Bool
    public var avatarColor: String?
    public var avatarID: String?
    public var isVisible: Bool

    public init(id: String, name: String, firstName: String? = nil, number: String = "",
                e164: String? = nil, isMe: Bool = false, avatarColor: String? = nil,
                avatarID: String? = nil, isVisible: Bool = true) {
        self.id = id
        self.name = name
        self.firstName = firstName
        self.number = number
        self.e164 = e164
        self.isMe = isMe
        self.avatarColor = avatarColor
        self.avatarID = avatarID
        self.isVisible = isVisible
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        firstName = try c.decodeIfPresent(String.self, forKey: .firstName)
        number = try c.decodeIfPresent(String.self, forKey: .number) ?? ""
        e164 = try c.decodeIfPresent(String.self, forKey: .e164)
        isMe = try c.decodeIfPresent(Bool.self, forKey: .isMe) ?? false
        avatarColor = try c.decodeIfPresent(String.self, forKey: .avatarColor)
        avatarID = try c.decodeIfPresent(String.self, forKey: .avatarID)
        isVisible = try c.decodeIfPresent(Bool.self, forKey: .isVisible) ?? true
    }

    /// What to call this person in a list or a group bubble.
    public var displayName: String {
        if !name.isEmpty { return name }
        if !number.isEmpty { return number }
        return "Unknown"
    }

    public var shortName: String {
        if let firstName, !firstName.isEmpty { return firstName }
        return displayName
    }
}

public enum MessageStatus: String, Codable, Sendable {
    case sending, sent, delivered, read, failed, received, deleted

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = MessageStatus(rawValue: raw) ?? .received
    }

    public var isOutgoingPending: Bool { self == .sending }
}

public struct LatestMessage: Codable, Hashable, Sendable {
    public var id: String?
    public var text: String
    public var fromMe: Bool
    public var timestamp: Int64
    public var status: MessageStatus?
    public var hasMedia: Bool
    public var senderName: String?

    public init(id: String? = nil, text: String, fromMe: Bool, timestamp: Int64,
                status: MessageStatus? = nil, hasMedia: Bool = false, senderName: String? = nil) {
        self.id = id
        self.text = text
        self.fromMe = fromMe
        self.timestamp = timestamp
        self.status = status
        self.hasMedia = hasMedia
        self.senderName = senderName
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id)
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        fromMe = try c.decodeIfPresent(Bool.self, forKey: .fromMe) ?? false
        timestamp = try c.decodeIfPresent(Int64.self, forKey: .timestamp) ?? 0
        status = try c.decodeIfPresent(MessageStatus.self, forKey: .status)
        hasMedia = try c.decodeIfPresent(Bool.self, forKey: .hasMedia) ?? false
        senderName = try c.decodeIfPresent(String.self, forKey: .senderName)
    }
}

public struct Conversation: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var isGroup: Bool
    public var isRCS: Bool
    public var unread: Bool
    public var unreadCount: Int?
    public var timestamp: Int64
    public var folder: Folder
    public var muted: Bool
    public var readOnly: Bool
    public var pinned: Bool
    public var avatarColor: String?
    public var avatarParticipantID: String?
    public var latestMessage: LatestMessage?
    public var participants: [Participant]
    public var selfParticipantID: String?
    /// Deleted or in the phone's trash; never listed.
    public var deleted: Bool = false

    public init(id: String, name: String, isGroup: Bool = false, isRCS: Bool = false,
                unread: Bool = false, unreadCount: Int? = nil, timestamp: Int64 = 0,
                folder: Folder = .inbox, muted: Bool = false, readOnly: Bool = false,
                pinned: Bool = false, avatarColor: String? = nil, avatarParticipantID: String? = nil,
                latestMessage: LatestMessage? = nil, participants: [Participant] = [],
                selfParticipantID: String? = nil) {
        self.id = id
        self.name = name
        self.isGroup = isGroup
        self.isRCS = isRCS
        self.unread = unread
        self.unreadCount = unreadCount
        self.timestamp = timestamp
        self.folder = folder
        self.muted = muted
        self.readOnly = readOnly
        self.pinned = pinned
        self.avatarColor = avatarColor
        self.avatarParticipantID = avatarParticipantID
        self.latestMessage = latestMessage
        self.participants = participants
        self.selfParticipantID = selfParticipantID
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        isGroup = try c.decodeIfPresent(Bool.self, forKey: .isGroup) ?? false
        isRCS = try c.decodeIfPresent(Bool.self, forKey: .isRCS) ?? false
        unread = try c.decodeIfPresent(Bool.self, forKey: .unread) ?? false
        unreadCount = try c.decodeIfPresent(Int.self, forKey: .unreadCount)
        timestamp = try c.decodeIfPresent(Int64.self, forKey: .timestamp) ?? 0
        folder = (try? c.decodeIfPresent(Folder.self, forKey: .folder)) ?? .inbox
        muted = try c.decodeIfPresent(Bool.self, forKey: .muted) ?? false
        readOnly = try c.decodeIfPresent(Bool.self, forKey: .readOnly) ?? false
        pinned = try c.decodeIfPresent(Bool.self, forKey: .pinned) ?? false
        avatarColor = try c.decodeIfPresent(String.self, forKey: .avatarColor)
        avatarParticipantID = try c.decodeIfPresent(String.self, forKey: .avatarParticipantID)
        latestMessage = try c.decodeIfPresent(LatestMessage.self, forKey: .latestMessage)
        participants = try c.decodeIfPresent([Participant].self, forKey: .participants) ?? []
        selfParticipantID = try c.decodeIfPresent(String.self, forKey: .selfParticipantID)
        deleted = try c.decodeIfPresent(Bool.self, forKey: .deleted) ?? false
    }

    /// The people in the conversation other than me.
    public var others: [Participant] {
        participants.filter { !$0.isMe && $0.id != selfParticipantID }
    }

    public var displayName: String {
        if !name.isEmpty { return name }
        let names = others.map(\.shortName)
        if names.isEmpty { return "Unknown" }
        return ListFormatter.localizedString(byJoining: names)
    }

    /// The participant whose picture stands for the conversation.
    public var avatarParticipant: Participant? {
        if let avatarParticipantID, let match = participants.first(where: { $0.id == avatarParticipantID }) {
            return match
        }
        return isGroup ? nil : others.first
    }

    public func participant(_ id: String) -> Participant? {
        participants.first { $0.id == id }
    }
}

public struct Media: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var mediaID: String
    public var key: String
    public var mime: String
    public var name: String
    public var size: Int64
    public var width: Int?
    public var height: Int?
    public var thumbnailMediaID: String?
    public var thumbnailKey: String?
    public var isFullSize: Bool
    /// The bytes, when the phone sent them inline instead of a download.
    public var inlineData: String?

    private enum CodingKeys: String, CodingKey {
        case id, mediaID, key, mime, name, size, width, height, thumbnailMediaID, thumbnailKey, isFullSize
        case inlineData = "data"
    }

    public init(id: String, mediaID: String, key: String, mime: String, name: String = "",
                size: Int64 = 0, width: Int? = nil, height: Int? = nil,
                thumbnailMediaID: String? = nil, thumbnailKey: String? = nil, isFullSize: Bool = true) {
        self.id = id
        self.mediaID = mediaID
        self.key = key
        self.mime = mime
        self.name = name
        self.size = size
        self.width = width
        self.height = height
        self.thumbnailMediaID = thumbnailMediaID
        self.thumbnailKey = thumbnailKey
        self.isFullSize = isFullSize
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        mediaID = try c.decodeIfPresent(String.self, forKey: .mediaID) ?? ""
        key = try c.decodeIfPresent(String.self, forKey: .key) ?? ""
        mime = try c.decodeIfPresent(String.self, forKey: .mime) ?? "application/octet-stream"
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        size = try c.decodeIfPresent(Int64.self, forKey: .size) ?? 0
        width = try c.decodeIfPresent(Int.self, forKey: .width)
        height = try c.decodeIfPresent(Int.self, forKey: .height)
        thumbnailMediaID = try c.decodeIfPresent(String.self, forKey: .thumbnailMediaID)
        thumbnailKey = try c.decodeIfPresent(String.self, forKey: .thumbnailKey)
        isFullSize = try c.decodeIfPresent(Bool.self, forKey: .isFullSize) ?? true
        inlineData = try c.decodeIfPresent(String.self, forKey: .inlineData)
    }

    public var isImage: Bool { mime.hasPrefix("image/") }
    public var isVideo: Bool { mime.hasPrefix("video/") }
    public var isAudio: Bool { mime.hasPrefix("audio/") }
    public var isContactCard: Bool { mime == "text/x-vcard" || mime == "text/vcard" }

    /// Width over height, when the phone told us the size.
    public var aspectRatio: CGFloat? {
        guard let width, let height, width > 0, height > 0 else { return nil }
        return CGFloat(width) / CGFloat(height)
    }

    public var downloadable: Bool { inlineData != nil || (!mediaID.isEmpty && !key.isEmpty) }
}

public struct Reaction: Codable, Hashable, Sendable {
    public var emoji: String
    public var participantIDs: [String]
    public var mine: Bool

    public init(emoji: String, participantIDs: [String], mine: Bool) {
        self.emoji = emoji
        self.participantIDs = participantIDs
        self.mine = mine
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        emoji = try c.decodeIfPresent(String.self, forKey: .emoji) ?? ""
        participantIDs = try c.decodeIfPresent([String].self, forKey: .participantIDs) ?? []
        mine = try c.decodeIfPresent(Bool.self, forKey: .mine) ?? false
    }
}

public struct Message: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var tmpID: String?
    public var conversationID: String
    public var participantID: String
    public var fromMe: Bool
    public var timestamp: Int64
    public var status: MessageStatus
    public var statusDetail: String?
    public var text: String
    public var subject: String?
    public var media: [Media]
    public var reactions: [Reaction]
    public var replyToID: String?
    public var isSystem: Bool
    public var isRCS: Bool

    public init(id: String, tmpID: String? = nil, conversationID: String, participantID: String = "",
                fromMe: Bool, timestamp: Int64, status: MessageStatus, statusDetail: String? = nil,
                text: String, subject: String? = nil, media: [Media] = [], reactions: [Reaction] = [],
                replyToID: String? = nil, isSystem: Bool = false, isRCS: Bool = false) {
        self.id = id
        self.tmpID = tmpID
        self.conversationID = conversationID
        self.participantID = participantID
        self.fromMe = fromMe
        self.timestamp = timestamp
        self.status = status
        self.statusDetail = statusDetail
        self.text = text
        self.subject = subject
        self.media = media
        self.reactions = reactions
        self.replyToID = replyToID
        self.isSystem = isSystem
        self.isRCS = isRCS
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        tmpID = try c.decodeIfPresent(String.self, forKey: .tmpID)
        conversationID = try c.decodeIfPresent(String.self, forKey: .conversationID) ?? ""
        participantID = try c.decodeIfPresent(String.self, forKey: .participantID) ?? ""
        fromMe = try c.decodeIfPresent(Bool.self, forKey: .fromMe) ?? false
        timestamp = try c.decodeIfPresent(Int64.self, forKey: .timestamp) ?? 0
        status = try c.decodeIfPresent(MessageStatus.self, forKey: .status) ?? .received
        statusDetail = try c.decodeIfPresent(String.self, forKey: .statusDetail)
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        subject = try c.decodeIfPresent(String.self, forKey: .subject)
        media = try c.decodeIfPresent([Media].self, forKey: .media) ?? []
        reactions = try c.decodeIfPresent([Reaction].self, forKey: .reactions) ?? []
        replyToID = try c.decodeIfPresent(String.self, forKey: .replyToID)
        isSystem = try c.decodeIfPresent(Bool.self, forKey: .isSystem) ?? false
        isRCS = try c.decodeIfPresent(Bool.self, forKey: .isRCS) ?? false
    }

    public var date: Date { Date(timeIntervalSince1970: TimeInterval(timestamp) / 1000) }
    public var isDeleted: Bool { status == .deleted }
    public var hasText: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

public struct Contact: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var number: String
    public var avatarColor: String?
    public var participantID: String?

    public init(id: String, name: String, number: String, avatarColor: String? = nil, participantID: String? = nil) {
        self.id = id
        self.name = name
        self.number = number
        self.avatarColor = avatarColor
        self.participantID = participantID
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        number = try c.decodeIfPresent(String.self, forKey: .number) ?? ""
        avatarColor = try c.decodeIfPresent(String.self, forKey: .avatarColor)
        participantID = try c.decodeIfPresent(String.self, forKey: .participantID)
    }
}

public struct SIMCard: Codable, Hashable, Sendable {
    public var slot: Int
    public var name: String
    public var number: String
    public var color: String?

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        slot = try c.decodeIfPresent(Int.self, forKey: .slot) ?? 0
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        number = try c.decodeIfPresent(String.self, forKey: .number) ?? ""
        color = try c.decodeIfPresent(String.self, forKey: .color)
    }
}

public struct PhoneSettings: Codable, Hashable, Sendable {
    public var sims: [SIMCard]
    public var rcsEnabled: Bool
    public var readReceipts: Bool
    public var typingIndicators: Bool

    public init() {
        sims = []
        rcsEnabled = false
        readReceipts = false
        typingIndicators = false
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sims = try c.decodeIfPresent([SIMCard].self, forKey: .sims) ?? []
        rcsEnabled = try c.decodeIfPresent(Bool.self, forKey: .rcsEnabled) ?? false
        readReceipts = try c.decodeIfPresent(Bool.self, forKey: .readReceipts) ?? false
        typingIndicators = try c.decodeIfPresent(Bool.self, forKey: .typingIndicators) ?? false
    }
}

public struct TypingEvent: Codable, Hashable, Sendable {
    public var conversationID: String
    public var participantID: String?
    public var typing: Bool
}

public struct ConnectionEvent: Codable, Hashable, Sendable {
    public var state: String
    public var error: String?
}

public struct AlertEvent: Codable, Hashable, Sendable {
    public var kind: String
    public var raw: String?
}
