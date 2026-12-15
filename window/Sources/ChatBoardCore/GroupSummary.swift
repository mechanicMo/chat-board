import Foundation

// What a folded card says about all its chats. Every chat names its own next step in chat_status (`next_step`), so
// this only puts those together: nothing calls a model, and it is never older than the rows it sums up.
// Mo, 2026-12-14: a folded card showed one chat's question, which said nothing about the rest of the group.
public enum GroupSummary {
    public struct Part: Equatable, Sendable {
        public let text: String
        public let isUnread: Bool
        public init(_ text: String, isUnread: Bool) {
            self.text = text
            self.isUnread = isUnread
        }
    }

    // The steps waiting on the person (unread first, then questions before moves, then the card's own order), at most
    // `limit` of them, then how many more there are, how many chats are ready to close and how many are working.
    public static func parts(_ chats: [Chat], limit: Int = 3, isUnread: (Chat) -> Bool) -> [Part] {
        let waiting = chats.enumerated()
            .filter { $0.element.kind == .question || $0.element.kind == .yourMove }
            .map { (index: $0.offset, chat: $0.element, unread: isUnread($0.element)) }
            .sorted { a, b in
                if a.unread != b.unread { return a.unread }
                if a.chat.kind != b.chat.kind { return a.chat.kind == .question }
                return a.index < b.index
            }
        // Room for one more step beats a line that says "1 more".
        let shown = waiting.count == limit + 1 ? waiting.count : limit
        var parts = waiting.prefix(shown).map { Part(sentence(step($0.chat)), isUnread: $0.unread) }
        let rest = waiting.dropFirst(shown)
        if !rest.isEmpty { parts.append(Part("\(rest.count) more waiting on you.", isUnread: rest.contains { $0.unread })) }
        for (kind, words) in [(Kind.ready, "ready to close"), (.working, "working")] {
            let some = chats.filter { $0.kind == kind }
            if !some.isEmpty { parts.append(Part("\(some.count) \(words).", isUnread: kind == .ready && some.contains(where: isUnread))) }
        }
        return parts
    }

    // The chat's own words for its next step, else its task name.
    static func step(_ chat: Chat) -> String {
        if !chat.nextStep.isEmpty { return chat.nextStep }
        let parsed = TitleParse.parse(chat.title)
        return parsed.project == nil || parsed.task.isEmpty ? chat.title : parsed.task
    }

    static func sentence(_ text: String) -> String {
        guard let first = text.first else { return "" }
        let ends = text.last.map { ".!?…".contains($0) } ?? false
        return first.uppercased() + text.dropFirst() + (ends ? "" : ".")
    }
}

// A chat's next step from what it reported since the person last wrote: its own `nextStep`, else the first part of
// its `left` (chats that haven't reported since the mod learned `next_step`). Empty when it said neither.
public func nextStep(_ row: [String: Any]?, now: Double = Date().timeIntervalSince1970 * 1000) -> String {
    guard let row else { return "" }
    // A card waiting in the chat is newer than anything the chat reported.
    if waitingOn(row["pending"] as? [String: Any], now: now) != nil { return "" }
    guard let verdict = row["verdict"] as? [String: Any], number(verdict["at"]) >= number(row["userAt"]),
          verdict["isDone"] as? Bool != true else { return "" }
    let own = (verdict["nextStep"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    return own.isEmpty ? firstClause(verdict["left"] as? String ?? "") : own
}

// Up to the first sentence end, semicolon or ", then", and no longer than `limit`, cut between words.
func firstClause(_ text: String, limit: Int = 60) -> String {
    var clause = text
    if let stop = clause.range(of: #"[.!?](\s|$)|;|, then "#, options: .regularExpression) {
        clause = String(clause[..<stop.lowerBound])
    }
    clause = clause.trimmingCharacters(in: .whitespacesAndNewlines)
    guard clause.count > limit else { return clause }
    let head = clause.prefix(limit)
    let cut = head.lastIndex(of: " ").map { head[..<$0] } ?? head
    return cut.trimmingCharacters(in: CharacterSet(charactersIn: " ,:-")) + "…"
}
