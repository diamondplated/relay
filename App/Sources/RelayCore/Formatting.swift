import Foundation

public enum RelayFormat {
    /// The time beside a conversation in the list: "9:41 AM", "Yesterday",
    /// "Tuesday", or a short date.
    public static func listTimestamp(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        if calendar.isDateInYesterday(date) || isYesterday(date, now: now, calendar: calendar) {
            return "Yesterday"
        }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        if days >= 0 && days < 7 {
            return date.formatted(.dateTime.weekday(.wide))
        }
        if calendar.component(.year, from: date) == calendar.component(.year, from: now) {
            return date.formatted(.dateTime.month(.abbreviated).day())
        }
        return date.formatted(date: .numeric, time: .omitted)
    }

    /// The centered line between days in a conversation: "Today 9:41 AM",
    /// "Yesterday 6:02 PM", "Tuesday 6:02 PM", "Nov 28 at 6:02 PM".
    public static func daySeparator(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        if calendar.isDate(date, inSameDayAs: now) { return "Today \(time)" }
        if isYesterday(date, now: now, calendar: calendar) { return "Yesterday \(time)" }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        if days >= 0 && days < 7 {
            return "\(date.formatted(.dateTime.weekday(.wide))) \(time)"
        }
        if calendar.component(.year, from: date) == calendar.component(.year, from: now) {
            return "\(date.formatted(.dateTime.month(.abbreviated).day())) at \(time)"
        }
        return "\(date.formatted(.dateTime.month(.abbreviated).day().year())) at \(time)"
    }

    private static func isYesterday(_ date: Date, now: Date, calendar: Calendar) -> Bool {
        guard let yesterday = calendar.date(byAdding: .day, value: -1, to: now) else { return false }
        return calendar.isDate(date, inSameDayAs: yesterday)
    }

    /// Two letters for an avatar without a picture.
    public static func initials(_ name: String) -> String {
        let words = name
            .split(whereSeparator: { $0.isWhitespace || $0 == "-" })
            .filter { word in word.first.map { $0.isLetter } ?? false }
        if words.isEmpty {
            return ""
        }
        let first = words.first.map { String($0.prefix(1)) } ?? ""
        let last = words.count > 1 ? words.last.map { String($0.prefix(1)) } ?? "" : ""
        return (first + last).uppercased()
    }

    public static func byteCount(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /// The preview under a conversation's name.
    public static func preview(_ latest: LatestMessage?, isGroup: Bool) -> String {
        guard let latest else { return "" }
        var body = latest.text.replacingOccurrences(of: "\n", with: " ")
        if body.isEmpty && latest.hasMedia { body = "Attachment" }
        if latest.fromMe { return "You: \(body)" }
        if isGroup, let sender = latest.senderName, !sender.isEmpty {
            return "\(sender): \(body)"
        }
        return body
    }
}

/// How a run of messages is laid out: where the day lines go, which bubbles
/// group together, and which one carries the sender's name or the tail.
public struct MessageRow: Identifiable, Hashable, Sendable {
    public enum Position: Hashable, Sendable {
        case single, first, middle, last

        public var hasTail: Bool { self == .single || self == .last }
        public var startsGroup: Bool { self == .single || self == .first }
    }

    public var id: String { message.id }
    public var message: Message
    public var position: Position
    /// A day line goes above this row.
    public var daySeparator: Date?
    /// Show the sender's name above the bubble (groups, incoming, first of a run).
    public var showsSender: Bool
    /// The delivery line under the last outgoing message ("Delivered", "Read").
    public var showsStatus: Bool
}

public enum MessageLayout {
    /// Messages from one sender closer together than this read as one run.
    public static let groupingWindow: Int64 = 3 * 60 * 1000
    /// A gap longer than this gets its own time line even on the same day.
    public static let separatorGap: Int64 = 60 * 60 * 1000

    public static func rows(for messages: [Message], isGroup: Bool, calendar: Calendar = .current) -> [MessageRow] {
        var rows: [MessageRow] = []
        rows.reserveCapacity(messages.count)
        let lastOutgoing = messages.lastIndex { $0.fromMe && !$0.isSystem }
        for (index, message) in messages.enumerated() {
            let previous = index > 0 ? messages[index - 1] : nil
            let next = index + 1 < messages.count ? messages[index + 1] : nil

            var separator: Date?
            if let previous {
                let newDay = !calendar.isDate(previous.date, inSameDayAs: message.date)
                let longGap = message.timestamp - previous.timestamp > separatorGap
                if newDay || longGap { separator = message.date }
            } else {
                separator = message.date
            }

            let joinsPrevious = previous.map { continues($0, into: message) } ?? false
                && separator == nil
            let joinsNext: Bool = {
                guard let next else { return false }
                guard continues(message, into: next) else { return false }
                let nextNewDay = !calendar.isDate(message.date, inSameDayAs: next.date)
                let nextLongGap = next.timestamp - message.timestamp > separatorGap
                return !(nextNewDay || nextLongGap)
            }()

            let position: MessageRow.Position
            switch (joinsPrevious, joinsNext) {
            case (false, false): position = .single
            case (false, true): position = .first
            case (true, true): position = .middle
            case (true, false): position = .last
            }

            rows.append(MessageRow(
                message: message,
                position: message.isSystem ? .single : position,
                daySeparator: separator,
                showsSender: isGroup && !message.fromMe && !message.isSystem && position.startsGroup,
                showsStatus: index == lastOutgoing
            ))
        }
        return rows
    }

    private static func continues(_ a: Message, into b: Message) -> Bool {
        !a.isSystem && !b.isSystem
            && a.fromMe == b.fromMe
            && a.participantID == b.participantID
            && b.timestamp - a.timestamp < groupingWindow
    }
}
