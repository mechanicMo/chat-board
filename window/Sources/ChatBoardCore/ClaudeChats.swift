import Foundation

// Regular Claude chats on the board (Mo, 2026-12-12): the board lists them beside the Claude Code chats, with a
// selector for one kind, the other, or both. The list comes from Claude's own cache (ClaudeChatCache.swift).
//
// No mod runs inside a regular chat, so it can't report a question or that it is finished. What Claude does record is
// when its last reply ended and when the person last read the chat, which gives two states: a new reply the person
// hasn't opened (drawn like "your move"), and nothing new (quiet).

// Which chats the board lists. The order is the selector's, left to right, like Claude's own sidebar and then "both".
public enum Showing: String, CaseIterable, Sendable {
    case chat, code, both

    public var label: String {
        switch self {
        case .chat: "Claude chats"
        case .code: "Claude Code chats"
        case .both: "Both, with quiet Claude chats left out"
        }
    }

    // The saved choice, from <share>/view.json: {"showing": "both"}. Missing or unknown: Claude Code only, the board
    // as it was before regular chats.
    public static func saved(_ data: Data?) -> Showing {
        guard let data, let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let made = (object["showing"] as? String).flatMap(Showing.init(rawValue:)) else { return .code }
        return made
    }

    public var data: Data { Data("{\"showing\": \"\(rawValue)\"}\n".utf8) }
}

public enum ClaudeChats {
    // A reply that ended this soon after the person's last read was read as it arrived: they were watching it
    // stream. Measured on real chats 2026-12-12: 23 s and 81 s for chats that were plainly read.
    public static let watchedGapMs: Double = 2 * 60000
    // In the merged view a regular chat with a new reply shows for this long, then joins the quiet ones.
    public static let newReplyWindowMs: Double = 3 * 24 * 60 * 60000
    // In the merged view a regular chat shows while it was active this recently.
    public static let activeWindowMs: Double = 24 * 60 * 60000

    public static let newReplyLine = "New reply, not opened"
    // A regular chat's id on the board is this plus Claude's uuid for it, so the layout can tell the two kinds of
    // chat apart even while the list of regular chats can't be read. Its localId is the bare uuid, for the link.
    public static let idPrefix = "chat:"

    // "2026-12-12T19:34:11.123456Z" (or "+00:00") as ms since 1970; 0 for anything else. Claude writes these in UTC
    // with microseconds, which the system's ISO parser refuses.
    public static func time(_ value: Any?) -> Double {
        guard let text = value as? String, text.utf8.count >= 19 else { return 0 }
        let units = Array(text.utf8)
        func number(_ from: Int, _ count: Int) -> Int? {
            var value = 0
            for index in from..<(from + count) {
                guard units[index] >= 48, units[index] <= 57 else { return nil }
                value = value * 10 + Int(units[index] - 48)
            }
            return value
        }
        guard units[4] == 45, units[7] == 45, units[10] == 84 || units[10] == 32, units[13] == 58, units[16] == 58,
              let year = number(0, 4), let month = number(5, 2), let day = number(8, 2),
              let hour = number(11, 2), let minute = number(14, 2), let second = number(17, 2),
              (1...12).contains(month), (1...31).contains(day), hour < 24, minute < 60, second < 61 else { return 0 }
        var fraction = 0.0
        var at = 19
        if at < units.count, units[at] == 46 {
            at += 1
            var scale = 0.1
            while at < units.count, units[at] >= 48, units[at] <= 57 {
                fraction += Double(units[at] - 48) * scale
                scale /= 10
                at += 1
            }
        }
        // Only UTC is understood: "Z", "+00:00", or nothing.
        let zone = String(decoding: units[at...], as: UTF8.self)
        guard zone.isEmpty || zone == "Z" || zone == "+00:00" || zone == "+0000" else { return 0 }
        // Days since 1970 for a civil date (Howard Hinnant's days_from_civil).
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yearOfEra = y - era * 400
        let dayOfYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        let days = era * 146097 + dayOfEra - 719468
        let seconds: Int = days * 86400 + hour * 3600 + minute * 60 + second
        return (Double(seconds) + fraction) * 1000
    }

    // The board's entry for one regular chat, from its row in Claude's cache; nil for an archived or temporary chat
    // or a row with no id.
    public static func chat(row: [String: Any]) -> Chat? {
        guard let id = row["uuid"] as? String, !id.isEmpty,
              row["is_archived"] as? Bool != true, row["is_temporary"] as? Bool != true else { return nil }
        let updated = time(row["updated_at"])
        let read = time(row["last_read_at"])
        let settled = time(row["last_settled_at"])
        let isNew = settled > 0 && settled - read > watchedGapMs
        let name = (row["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var made = Chat(id: idPrefix + id, localId: id, title: name.isEmpty ? "Untitled chat" : name,
                        kind: isNew ? .yourMove : .quiet, line: isNew ? newReplyLine : "",
                        activeAt: max(updated, settled), focusedAt: read,
                        finishedAt: settled,
                        // A reply read as it arrived counts as seen, so the row isn't marked unread.
                        viewedAt: isNew ? read : max(read, settled))
        made.source = .chat
        // Only Claude's own menu can rename a regular chat.
        made.nameIsPersons = true
        made.isVoice = row["platform"] as? String == "VOICE"
        made.isStarred = row["is_starred"] as? Bool == true
        made.claudeProject = ((row["project"] as? [String: Any])?["name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        made.summary = (row["summary"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        made.waitingSince = isNew ? settled : 0
        return made
    }

    public static func chats(rows: [[String: Any]]) -> [Chat] {
        var seen = Set<String>()
        return rows.compactMap(chat(row:)).filter { seen.insert($0.id).inserted }
    }

    // True when a chat belongs in the merged view. Every Claude Code chat does. A regular chat does only while it
    // needs the person or is live: a new reply from the last three days, active in the last day, or put somewhere
    // on the board by hand (pinned, or moved). Everything else is "quiet" and stays in the Chat view.
    public static func showsInMerged(_ chat: Chat, layout: BoardLayout, now: Double) -> Bool {
        guard chat.source == .chat else { return true }
        if chat.kind == .yourMove, now - chat.finishedAt <= newReplyWindowMs { return true }
        if now - chat.activeAt <= activeWindowMs { return true }
        return layout.isPinned(chat.id) || layout.manual.contains(chat.id)
    }

    // The chats a view lists, from all of them.
    public static func visible(_ chats: [Chat], showing: Showing, layout: BoardLayout, now: Double) -> [Chat] {
        switch showing {
        case .code: chats.filter { $0.source == .code }
        case .chat: chats.filter { $0.source == .chat }
        case .both: chats.filter { showsInMerged($0, layout: layout, now: now) }
        }
    }

    // The line of counts under the board's title. Questions, moves and ready chats are counted among the Claude Code
    // chats; a regular chat can only have a new reply, which is counted on its own.
    public static func countsLine(_ chats: [Chat], showing: Showing) -> String {
        let code = chats.filter { $0.source == .code }
        let replies = chats.filter { $0.source == .chat && $0.kind == .yourMove }.count
        let repliesText = "\(replies) new \(replies == 1 ? "reply" : "replies")"
        if showing == .chat {
            let all = chats.filter { $0.source == .chat }.count
            return "\(repliesText) · \(all) \(all == 1 ? "chat" : "chats")"
        }
        let line = "\(code.filter { $0.kind == .question }.count) questions · \(code.filter { $0.kind == .yourMove }.count) your move · \(code.filter { $0.kind == .ready }.count) ready"
        return showing == .both && replies > 0 ? line + " · " + repliesText : line
    }

    // The words search can find a regular chat by beyond its title: Claude's own summary of it, folded the way
    // Transcript folds what was said in a Claude Code chat.
    public static func said(_ chat: Chat) -> String {
        " " + Search.words(chat.summary).joined(separator: " ") + " "
    }
}
