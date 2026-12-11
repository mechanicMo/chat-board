import Foundation
import Testing
@testable import ChatBoardCore

private let now: Double = 10_000_000_000

private func record(_ extra: [String: Any] = [:]) -> [String: Any] {
    var base: [String: Any] = ["sessionId": "local_1", "cliSessionId": "cli-1", "title": "A chat",
                               "cwd": "/Users/someone/projects/site", "lastActivityAt": 100, "lastFocusedAt": 50]
    base.merge(extra) { $1 }
    return base
}

private func listed(_ record: [String: Any], _ row: [String: Any]?) throws -> Chat {
    try #require(chat(record: record, row: row, privateFolders: [], now: now))
}

@Suite struct WaitedTooLongTests {
    // A question starts waiting when Claude marked it open, not when the turn ended.
    @Test func aQuestionWaitsFromClaudesOpenQuestionMark() throws {
        let row: [String: Any] = ["userAt": 1_000, "repliedAt": 5_000,
                                  "textQuestion": ["text": "Which printer?", "at": 5_000]]
        let asked = try listed(record(["standingAsk": ["at": 4_000], "lastTurnEdgeAt": 5_000]), row)
        #expect(asked.kind == .question)
        #expect(asked.waitingSince == 4_000)
    }

    // An open-question mark from before the person's last message is old and ignored.
    @Test func anOldQuestionMarkIsIgnored() throws {
        let row: [String: Any] = ["userAt": 6_000, "repliedAt": 9_000,
                                  "textQuestion": ["text": "Which printer?", "at": 9_000]]
        let asked = try listed(record(["standingAsk": ["at": 4_000], "lastTurnEdgeAt": 9_000]), row)
        #expect(asked.waitingSince == 9_000)
    }

    @Test func anOrangeChatWaitsFromWhenItsTurnEnded() throws {
        let row: [String: Any] = ["userAt": 1_000, "repliedAt": 7_000,
                                  "verdict": ["isDone": false, "left": "Mo reviews the draft", "at": 7_000]]
        let move = try listed(record(["lastTurnEdgeAt": 6_500]), row)
        #expect(move.kind == .yourMove)
        #expect(move.waitingSince == 7_000)
    }

    @Test func readyAndWorkingChatsAreNotWaiting() throws {
        let done: [String: Any] = ["userAt": 1_000, "repliedAt": 2_000, "verdict": ["isDone": true, "left": "", "at": 2_000]]
        #expect(try listed(record(), done).waitingSince == 0)
        #expect(try listed(record(), ["phase": "working", "userAt": 1_000]).waitingSince == 0)
    }

    @Test func markedOnlyPastTheLimit() throws {
        let row: [String: Any] = ["userAt": 1_000, "repliedAt": now - 61 * 60000,
                                  "verdict": ["isDone": false, "left": "x", "at": now - 61 * 60000]]
        let old = try listed(record(), row)
        #expect(waitedTooLong(old, now: now, limitMinutes: 60))
        #expect(!waitedTooLong(old, now: now, limitMinutes: 90))
        let fresh = ["userAt": 1_000, "repliedAt": now - 5 * 60000,
                     "verdict": ["isDone": false, "left": "x", "at": now - 5 * 60000]] as [String: Any]
        #expect(!waitedTooLong(try listed(record(), fresh), now: now, limitMinutes: 60))
    }

    @Test func theLimitComesFromConfigOrTheDefault() {
        #expect(Config.coldAfterMinutes(from: Data(#"{"coldAfterMinutes": 30}"#.utf8)) == 30)
        #expect(Config.coldAfterMinutes(from: Data(#"{"privateFolders": []}"#.utf8)) == defaultColdAfterMinutes)
        #expect(Config.coldAfterMinutes(from: Data(#"{"coldAfterMinutes": 0}"#.utf8)) == defaultColdAfterMinutes)
        #expect(Config.coldAfterMinutes(from: Data("not json".utf8)) == defaultColdAfterMinutes)
        #expect(Config.coldAfterMinutes(from: nil) == defaultColdAfterMinutes)
    }
}

@Suite struct ClaudeSummaryTests {
    private let summary: [String: Any] = ["status_category": "blocked", "status_detail": "Draft written",
                                          "needs_action": "Read the draft and say if it lands"]

    // No report from the chat this turn: Claude's own line replaces "Replied at ...".
    @Test func fillsInWhenTheChatReportedNothing() throws {
        let row: [String: Any] = ["userAt": 1_000, "repliedAt": 3_000]
        let filled = try listed(record(["postTurnSummary": summary, "lastTurnEdgeAt": 3_000]), row)
        #expect(filled.kind == .yourMove)
        #expect(filled.line == "Read the draft and say if it lands")
    }

    @Test func usesTheDetailWhenNothingIsAsked() throws {
        let row: [String: Any] = ["userAt": 1_000, "repliedAt": 3_000]
        let detailOnly: [String: Any] = ["status_category": "completed", "status_detail": "Pushed the fix", "needs_action": ""]
        #expect(try listed(record(["postTurnSummary": detailOnly, "lastTurnEdgeAt": 3_000]), row).line == "Pushed the fix")
    }

    // The chat's own report always wins.
    @Test func neverReplacesTheChatsOwnReport() throws {
        let row: [String: Any] = ["userAt": 1_000, "repliedAt": 3_000,
                                  "verdict": ["isDone": false, "left": "Mo picks a name", "at": 3_000]]
        #expect(try listed(record(["postTurnSummary": summary, "lastTurnEdgeAt": 3_000]), row).line == "Left: Mo picks a name")
    }

    // A summary of a turn from before the person last wrote is old news.
    @Test func ignoresASummaryOlderThanThePersonsMessage() throws {
        let row: [String: Any] = ["userAt": 5_000, "repliedAt": 3_000]
        #expect(try listed(record(["postTurnSummary": summary, "lastTurnEdgeAt": 3_000]), row).line.hasPrefix("Replied at "))
    }

    // It only fills in the line; it never turns a chat green or purple.
    @Test func neverChangesTheColor() throws {
        let row: [String: Any] = ["userAt": 1_000, "repliedAt": 3_000]
        let done: [String: Any] = ["status_category": "completed", "status_detail": "All done", "asks_user": true]
        #expect(try listed(record(["postTurnSummary": done, "lastTurnEdgeAt": 3_000]), row).kind == .yourMove)
    }
}

@Suite struct NeedsYouCountTests {
    @Test func countsPurpleAndOrangeOnly() {
        func make(_ kind: Kind, _ id: String) -> Chat {
            Chat(id: id, localId: "local_" + id, title: id, kind: kind, line: "", activeAt: 0, focusedAt: 0)
        }
        let counts = needsYou([make(.question, "a"), make(.yourMove, "b"), make(.yourMove, "c"),
                               make(.ready, "d"), make(.working, "e")])
        #expect(counts == NeedsYou(questions: 1, moves: 2))
        #expect(counts.total == 3)
        #expect(needsYou([]).total == 0)
    }
}

@Suite struct ClosedTodayTests {
    private func archived(_ id: String, at: Double, extra: [String: Any] = [:]) -> [String: Any] {
        var base: [String: Any] = ["sessionId": id, "title": "Chat " + id, "isArchived": true, "archiveSetAtMs": at,
                                   "cwd": "/Users/someone/projects/site"]
        base.merge(extra) { $1 }
        return base
    }

    @Test func listsTheLastDayNewestFirst() {
        let closed = closedToday([archived("a", at: now - 3_600_000), archived("b", at: now - 60_000),
                                  archived("old", at: now - 25 * 3_600_000)], privateFolders: [], now: now)
        #expect(closed.map(\.id) == ["b", "a"])
        #expect(closed.first?.title == "Chat b")
    }

    @Test func leavesOutOpenChatsAndPrivateFolders() {
        let open = archived("open", at: now - 60_000, extra: ["isArchived": false])
        let secret = archived("secret", at: now - 60_000, extra: ["cwd": "/Users/someone/private/notes"])
        let noTime = archived("noTime", at: 0)
        #expect(closedToday([open, secret, noTime], privateFolders: ["/Users/someone/private"], now: now).isEmpty)
    }
}

@Suite struct PullRequestTests {
    private func pr(_ number: Int, _ state: String) -> [String: Any] {
        ["prNumber": number, "state": state, "url": "https://github.com/someone/repo/pull/\(number)", "repo": "someone/repo"]
    }

    @Test func noPullRequestsMeansNone() {
        #expect(pullRequest([:]) == nil)
        #expect(pullRequest(["prs": []]) == nil)
    }

    // The newest open one wins over a newer merged one: an open pull request is what still needs the person.
    @Test func prefersTheNewestOpenOne() {
        let found = pullRequest(["prs": [pr(3, "OPEN"), pr(5, "OPEN"), pr(7, "MERGED")]])
        #expect(found?.number == 5)
        #expect(found?.isOpen == true)
    }

    @Test func otherwiseTheNewestOfAnyState() {
        let found = pullRequest(["prs": [pr(3, "CLOSED"), pr(4, "MERGED")]])
        #expect(found == PullRequest(number: 4, state: "MERGED", url: "https://github.com/someone/repo/pull/4"))
        #expect(found?.isOpen == false)
    }

    @Test func aChatCarriesItsPullRequest() throws {
        let record: [String: Any] = ["sessionId": "local_1", "cliSessionId": "cli-1", "title": "A chat",
                                     "cwd": "/Users/someone/projects/site", "prs": [pr(8, "OPEN")]]
        #expect(try #require(chat(record: record, row: nil, privateFolders: [])).pullRequest?.number == 8)
    }

    @Test func anEntryWithNoNumberIsSkipped() {
        #expect(pullRequest(["prs": [["state": "OPEN"], pr(2, "OPEN")]])?.number == 2)
    }
}
