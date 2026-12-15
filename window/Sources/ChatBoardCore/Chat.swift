import Foundation

// Where a chat lives in Claude: its Code tab, or its Chat tab (a regular chat, see ClaudeChats.swift).
public enum ChatSource: String, Sendable {
    case code, chat
}

public struct Chat: Identifiable, Equatable, Sendable {
    public let id: String          // the CLI session id, which the mod and the shared order use
    public let localId: String     // the id the app's links use
    public let title: String
    public let kind: Kind
    public var line: String
    public let activeAt: Double
    public let focusedAt: Double
    public var parentLocalId: String?  // set for a side session the app started from another chat
    public let finishedAt: Double      // when the chat last finished a turn
    public let viewedAt: Double        // when the person last had the chat in front of them
    public var depth = 0               // 1 when drawn under its parent
    public let folder: String          // the last part of the folder the chat runs in, for matching it to a project
    public var nameIsPersons = false   // the person typed this name in Claude's own sidebar, so only Claude's menu can replace it
    public var buttons: [AnswerButton] = []  // the end-of-turn box's one or two buttons, or an orange chat's go-ahead, drawn on the board
    public var routineId: String? = nil      // set for a run of a scheduled routine, which the board labels so it isn't mistaken for a chat Mo opened
    public var isPhone = false               // started from the phone (see PhoneChats.swift); the row shows a phone icon under its age, like Claude's sidebar
    public var waitingSince: Double = 0      // when a purple or orange chat started waiting on the person (see NeedsYou.swift)
    public var pullRequest: PullRequest? = nil  // the pull request the chat opened or works on, from Claude's record
    public var source: ChatSource = .code    // a regular Claude chat is `.chat`; its id is "chat:<uuid>", its localId the uuid
    public var isVoice = false               // a regular chat held by voice
    public var isStarred = false             // starred in Claude
    public var claudeProject: String? = nil  // the Claude project a regular chat is filed in, which the board groups it by
    public var nextStep = ""                 // the chat's few words for what it waits on, for its folded card (see GroupSummary.swift)
    public var summary = ""                  // Claude's own summary of a regular chat, for the hover and search

    public init(id: String, localId: String, title: String, kind: Kind, line: String, activeAt: Double,
                focusedAt: Double, parentLocalId: String? = nil, finishedAt: Double = 0, viewedAt: Double = 0,
                depth: Int = 0, folder: String = "") {
        self.id = id
        self.localId = localId
        self.title = title
        self.kind = kind
        self.line = line
        self.activeAt = activeAt
        self.focusedAt = focusedAt
        self.parentLocalId = parentLocalId
        self.finishedAt = finishedAt
        self.viewedAt = viewedAt
        self.depth = depth
        self.folder = folder
    }
}

// True when `cwd` is one of the private folders or inside one. A folder that only shares a prefix
// (a "notes-old" next to "notes") does not count.
public func isPrivate(cwd: String, privateFolders: [String]) -> Bool {
    privateFolders.contains { folder in cwd == folder || cwd.hasPrefix(folder + "/") }
}

// Builds the board's entry for one of the app's chat records and the mod's row for it,
// or nil when the chat should not be listed.
// When each archived chat was archived, in ms. Claude jumps to another chat by itself right after an archive.
public func archiveTimes(_ records: [[String: Any]]) -> [Double] {
    records.compactMap { $0["isArchived"] as? Bool == true ? ($0["archiveSetAtMs"] as? NSNumber)?.doubleValue : nil }
}

// When the person last looked at a chat. A focus stamped within 3 s after an archive is Claude's own jump to the
// next chat, not the person reading it (measured 2026-11-24: 64 ms), so it keeps the last real view, `remembered`.
public func viewedAt(focusedAt: Double, archives: [Double], remembered: Double?) -> Double {
    let jumped = archives.contains { focusedAt >= $0 && focusedAt - $0 <= 3000 }
    return jumped ? min(remembered ?? 0, focusedAt) : focusedAt
}

public func chat(record: [String: Any], row: [String: Any]?, privateFolders: [String],
                 now: Double = Date().timeIntervalSince1970 * 1000,
                 archives: [Double] = [], remembered: Double? = nil) -> Chat? {
    guard record["isArchived"] as? Bool != true,
          let id = record["cliSessionId"] as? String,
          let localId = record["sessionId"] as? String else { return nil }
    // Runs of a scheduled routine are listed too, with a label: Claude files them under Routines, away from the chat
    // list, so without the board they go unseen (Mo, 2026-11-19).
    if isPrivate(cwd: record["cwd"] as? String ?? "", privateFolders: privateFolders) { return nil }
    // The person switched the mod off in this chat.
    if row?["isOff"] as? Bool == true { return nil }
    let (kind, described) = describe(row, now: now)
    var line = described
    // Nothing fresher from the chat itself: Claude's own one-line summary says more than "Replied at 3:41 PM."
    if kind == .yourMove, line.isEmpty || line.hasPrefix("Replied at "), let summary = claudeSummaryLine(record: record, row: row) {
        line = summary
    }
    let finishedAt = max(number(row?["repliedAt"]), number(record["lastTurnEdgeAt"]))
    var made = Chat(
        id: id,
        localId: localId,
        title: (record["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Untitled chat",
        kind: kind,
        line: line,
        activeAt: max(number(record["lastActivityAt"]), number(row?["userAt"]), number(row?["repliedAt"])),
        focusedAt: number(record["lastFocusedAt"]),
        // "Detach to top level" keeps spawnedFrom and adds lineageDetached, so a detached chat has no parent.
        parentLocalId: record["lineageDetached"] as? Bool == true
            ? nil : (record["spawnedFrom"] as? [String: Any])?["sessionId"] as? String,
        finishedAt: finishedAt,
        viewedAt: viewedAt(focusedAt: number(record["lastFocusedAt"]), archives: archives, remembered: remembered),
        folder: ((record["cwd"] as? String) ?? "").split(separator: "/").last.map(String.init) ?? ""
    ).with(nameIsPersons: record["titleSource"] as? String == "user", buttons: rowButtons(row, now: now),
           routineId: (record["scheduledTaskId"] as? String).flatMap { $0.isEmpty ? nil : $0 },
           isPhone: record["isPhone"] as? Bool == true)
    made.waitingSince = waitingSince(kind: kind, record: record, row: row, finishedAt: finishedAt)
    made.pullRequest = pullRequest(record)
    made.nextStep = nextStep(row, now: now)
    return made
}

extension Chat {
    func with(nameIsPersons: Bool, buttons: [AnswerButton] = [], routineId: String? = nil, isPhone: Bool = false) -> Chat {
        var copy = self
        copy.isPhone = isPhone
        copy.nameIsPersons = nameIsPersons
        copy.buttons = buttons
        copy.routineId = routineId
        return copy
    }
}
