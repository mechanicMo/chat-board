import Foundation

// Four additions from the sidebar research (docs/research/2026-12-10-sidebar-complaints.html), all read from data the
// board already loads: Claude's chat records and the mod's rows. Mo said yes to all four, 2026-12-11.

// MARK: How long a chat has waited on the person

// When a purple or orange chat started waiting on the person, in ms; 0 for a working or ready chat.
// A question starts when Claude marked it open (`standingAsk.at`, set only while a question waits), else when the card
// it is held on opened, else when its turn ended. Anything older than the person's last message doesn't count.
public func waitingSince(kind: Kind, record: [String: Any], row: [String: Any]?, finishedAt: Double) -> Double {
    guard kind == .question || kind == .yourMove else { return 0 }
    let since = number(row?["userAt"])
    if kind == .question {
        let asked = number((record["standingAsk"] as? [String: Any])?["at"])
        if asked > 0, asked >= since { return asked }
        let card = number((row?["pending"] as? [String: Any])?["at"])
        if card > 0, card >= since { return card }
    }
    return finishedAt
}

// The default for config.json's `coldAfterMinutes`: how long a chat waits before the board marks it.
// Claude keeps a chat's context warm for a while after each turn, and how long isn't the same for every account,
// so the board only says the context has *likely* gone cold.
public let defaultColdAfterMinutes: Double = 60

// True when a purple or orange chat has waited on the person at least `limitMinutes`.
public func waitedTooLong(_ chat: Chat, now: Double, limitMinutes: Double) -> Bool {
    chat.waitingSince > 0 && now - chat.waitingSince >= limitMinutes * 60000
}

// MARK: Claude's own summary, when the chat has reported nothing fresher

// Claude writes its own one-line status into each chat's record after every turn (`postTurnSummary`). The board's line
// comes from the chat's own report; this is used only when that report is missing and the line would otherwise read
// "Replied at 3:41 PM." or nothing. The turn it summarizes must have ended after the person last wrote.
public func claudeSummaryLine(record: [String: Any], row: [String: Any]?) -> String? {
    guard let summary = record["postTurnSummary"] as? [String: Any],
          number(record["lastTurnEdgeAt"]) >= number(row?["userAt"]) else { return nil }
    for key in ["needs_action", "status_detail"] {
        let text = (summary[key] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { return text }
    }
    return nil
}

// MARK: The menu bar count

public struct NeedsYou: Equatable, Sendable {
    public let questions: Int
    public let moves: Int
    public var total: Int { questions + moves }
}

// How many chats on the board have a question for the person (purple) and how many are the person's move (orange).
public func needsYou(_ chats: [Chat]) -> NeedsYou {
    NeedsYou(questions: chats.filter { $0.kind == .question }.count,
             moves: chats.filter { $0.kind == .yourMove }.count)
}

// MARK: Closed today

public struct ClosedChat: Equatable, Identifiable, Sendable {
    public let id: String        // the localId, which Claude's links open
    public let title: String
    public let archivedAt: Double
}

public let closedWindowMs: Double = 24 * 60 * 60000

// Chats archived in the last 24 hours, newest first. Private folders stay hidden here too.
public func closedToday(_ records: [[String: Any]], privateFolders: [String],
                        now: Double = Date().timeIntervalSince1970 * 1000) -> [ClosedChat] {
    records.compactMap { record -> ClosedChat? in
        guard record["isArchived"] as? Bool == true, let id = record["sessionId"] as? String else { return nil }
        let at = number(record["archiveSetAtMs"])
        guard at > 0, now - at <= closedWindowMs, now >= at,
              !isPrivate(cwd: record["cwd"] as? String ?? "", privateFolders: privateFolders) else { return nil }
        let title = (record["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Untitled chat"
        return ClosedChat(id: id, title: title, archivedAt: at)
    }
    .sorted { $0.archivedAt > $1.archivedAt }
}

// MARK: Pull request

// A pull request the chat opened or works on. Claude keeps these in the chat's record (`prs`) and marks the row in
// its own sidebar (the green icon Mo asked about, 2026-12-11). The board shows it as a small "PR #8" label.
public struct PullRequest: Equatable, Sendable {
    public let number: Int
    public let state: String     // as Claude records it: OPEN, MERGED, CLOSED, ...
    public let url: String
    public var isOpen: Bool { state.uppercased() == "OPEN" }
}

// The chat's pull request to show: its newest open one, else its newest of any state. Entries are in the order
// Claude added them, so the last one is the newest.
public func pullRequest(_ record: [String: Any]) -> PullRequest? {
    let all: [PullRequest] = ((record["prs"] as? [[String: Any]]) ?? []).compactMap { entry in
        guard let number = (entry["prNumber"] as? NSNumber)?.intValue, number > 0 else { return nil }
        return PullRequest(number: number, state: entry["state"] as? String ?? "", url: entry["url"] as? String ?? "")
    }
    return all.last(where: \.isOpen) ?? all.last
}
