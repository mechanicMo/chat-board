import Foundation
import Testing
@testable import ChatBoardCore

// Mo, 2026-11-17: a question with only one or two buttons shows them on the board; anything else stays as it was.
@Suite struct AnswerButtonTests {
    private func row(_ actions: [[String: Any]]?, ask: String? = "Fix it here?", extra: [String: Any] = [:]) -> [String: Any] {
        var end: [String: Any] = ["ask": ask as Any, "recap": "r", "at": 20]
        if let actions { end["actions"] = actions }
        return ["phase": "idle", "userAt": 10, "turnEnd": end].merging(extra) { $1 }
    }

    @Test func twoReplyButtons() {
        #expect(answerButtons(row([["label": "Yes, fix it"], ["label": "Not now"]]), now: 30)
            == [AnswerButton(label: "Yes, fix it"), AnswerButton(label: "Not now")])
    }

    @Test func oneAppButtonUsesTheBoardsWord() {
        #expect(answerButtons(row([["action": "commit", "label": ""]]), now: 30) == [AnswerButton(label: "Commit", action: "commit")])
    }

    @Test func threeButtonsShowNone() {
        #expect(answerButtons(row([["label": "A"], ["label": "B"], ["label": "C"]]), now: 30).isEmpty)
    }

    @Test func noActionsOrNoQuestionShowNone() {
        #expect(answerButtons(row(nil), now: 30).isEmpty)
        #expect(answerButtons(row([]), now: 30).isEmpty)
        #expect(answerButtons(row([["label": "Yes"]], ask: nil), now: 30).isEmpty)
        #expect(answerButtons(nil, now: 30).isEmpty)
    }

    @Test func aButtonWithNothingOnItShowsNone() {
        #expect(answerButtons(row([["label": "Yes"], ["label": " "]]), now: 30).isEmpty)
    }

    @Test func aQuestionOlderThanYourLastMessageShowsNone() {
        #expect(answerButtons(row([["label": "Yes"]], extra: ["userAt": 25]), now: 30).isEmpty)
    }

    @Test func aWorkingChatOrAWaitingCardShowsNone() {
        #expect(answerButtons(row([["label": "Yes"]], extra: ["phase": "working"]), now: 30).isEmpty)
        let card: [String: Any] = ["tool": "Bash", "at": 25, "asked": true]
        #expect(answerButtons(row([["label": "Yes"]], extra: ["pending": card]), now: 30).isEmpty)
    }

    @Test func aQuestionWrittenInTheReplyShowsNone() {
        let written: [String: Any] = ["phase": "idle", "userAt": 10, "textQuestion": ["text": "Want me to?", "at": 20]]
        #expect(answerButtons(written, now: 30).isEmpty)
    }

    @Test func theChatCarriesItsButtons() throws {
        let record: [String: Any] = ["cliSessionId": "s1", "sessionId": "local_1", "title": "[x] p - t"]
        let made = try #require(chat(record: record, row: row([["label": "Yes"]]), privateFolders: [], now: 30))
        #expect(made.buttons == [AnswerButton(label: "Yes")])
    }

    @Test func pressesOnlyTheMatchingButton() {
        #expect(buttonMatches("Yes, fix it", AnswerButton(label: "Yes, fix it")))
        #expect(!buttonMatches("Yes, fix it later", AnswerButton(label: "Yes, fix it")))
        #expect(buttonMatches("Commit changes", AnswerButton(label: "Commit", action: "commit")))
        #expect(!buttonMatches("More options for Commit", AnswerButton(label: "Commit", action: "commit")))
        #expect(!buttonMatches("", AnswerButton(label: "Yes")))
    }
}

// Mo, 2026-11-17: orange chats that are only waiting on a go-ahead get one button too.
@Suite struct GoAheadButtonTests {
    private func row(goAhead: Any? = "merge the branch", isDone: Bool = false, at: Double = 20, extra: [String: Any] = [:]) -> [String: Any] {
        var verdict: [String: Any] = ["isDone": isDone, "left": "Mo to OK the merge.", "purpose": "p", "at": at]
        if let goAhead { verdict["goAhead"] = goAhead }
        return ["phase": "idle", "userAt": 10, "verdict": verdict].merging(extra) { $1 }
    }

    @Test func anOrangeChatWithAGoAheadShowsOneButton() {
        let made = rowButtons(row(), now: 30)
        #expect(made == [AnswerButton(label: "Go ahead: merge the branch", reply: "Go ahead: merge the branch", since: 20)])
    }

    @Test func noGoAheadShowsNone() {
        #expect(rowButtons(row(goAhead: nil), now: 30).isEmpty)
        #expect(rowButtons(row(goAhead: "  "), now: 30).isEmpty)
        #expect(rowButtons(row(goAhead: 5), now: 30).isEmpty)
    }

    // A go-ahead can't be acted on while the chat's own background work is still running; it comes back once that ends.
    @Test func backgroundWorkHidesTheGoAheadUntilItEnds() {
        let running: [String: Any] = ["items": [["type": "shell", "label": "deploy"]], "at": 25]
        #expect(rowButtons(row(extra: ["background": running]), now: 30).isEmpty)
        #expect(rowButtons(row(extra: ["background": ["items": [], "at": 25]]), now: 30).count == 1)
    }

    @Test func aDoneOrOldReportShowsNone() {
        #expect(rowButtons(row(isDone: true), now: 30).isEmpty)
        #expect(rowButtons(row(extra: ["userAt": 25]), now: 30).isEmpty)
    }

    @Test func aQuestionWorkOrACardWinsOverTheGoAhead() {
        #expect(rowButtons(row(extra: ["phase": "working"]), now: 30).isEmpty)
        #expect(rowButtons(row(extra: ["pending": ["tool": "Bash", "at": 25, "asked": true]]), now: 30).isEmpty)
        #expect(rowButtons(row(extra: ["textQuestion": ["text": "Want me to?", "at": 20]]), now: 30).isEmpty)
        let asked = row(extra: ["turnEnd": ["ask": "Fix it?", "recap": "r", "actions": [["label": "Yes"]], "at": 20]])
        #expect(rowButtons(asked, now: 30) == [AnswerButton(label: "Yes")])
        let askedNoButtons = row(extra: ["turnEnd": ["ask": "Fix it?", "recap": "r", "at": 20]])
        #expect(rowButtons(askedNoButtons, now: 30).isEmpty)
    }

    @Test func theChatCarriesItsGoAhead() throws {
        let record: [String: Any] = ["cliSessionId": "s1", "sessionId": "local_1", "title": "[x] p - t"]
        let made = try #require(chat(record: record, row: row(), privateFolders: [], now: 30))
        #expect(made.kind == .yourMove)
        #expect(made.buttons.map(\.reply) == ["Go ahead: merge the branch"])
    }
}

@Suite struct ReplyGateTests {
    private let records: [[String: Any]] = [["sessionId": "local_a", "lastFocusedAt": 100.0], ["sessionId": "local_b", "lastFocusedAt": 300.0]]

    @Test func onlyTheMostRecentlyFocusedChatIsOpen() {
        #expect(isFrontChat("local_b", records: records))
        #expect(!isFrontChat("local_a", records: records))
        #expect(!isFrontChat("local_missing", records: records))
        #expect(!isFrontChat("local_a", records: []))
    }

    // 2026-12-01: a phone chat has no record, so its go-ahead waited for a lastFocusedAt that never comes.
    // Lines copied in shape from Claude's main.log.
    @Test func aPhoneChatIsOpenWhenClaudesLogLastFocusedIt() {
        let log = """
        2026-12-01 13:28:59 [info] [CCD] LocalSessions.setFocusedSession: sessionId=local_a
        2026-12-01 13:29:54 [info] [CCD] LocalSessions.setFocusedSession: sessionId=session_phone
        2026-12-01 13:29:54 [info] handoff: publishing session_phone
        """
        #expect(isFrontChat("session_phone", records: records, logTail: log))
        #expect(!isFrontChat("session_other", records: records, logTail: log))
        // A chat with a record still goes by its record, never the log.
        #expect(!isFrontChat("local_a", records: records, logTail: log))
        #expect(!isFrontChat("session_phone", records: records, logTail: log + "\nLocalSessions.setFocusedSession: sessionId=local_b"))
        #expect(!isFrontChat("session_phone", records: records, logTail: log + "\nLocalSessions.setFocusedSession: sessionId=null"))
        #expect(!isFrontChat("session_phone", records: records))
    }

    // Verbatim from Claude's main.log during Mo's failed clicks (2026-12-01).
    @Test func theRealLogFromTheFailedClicksNamesThePhoneChat() {
        let phone = "session_01NuRnG2QY6WrWC7YeeTett6"
        let atClick = """
        2026-12-01 13:30:18 [info] [CCD] LocalSessions.setFocusedSession: sessionId=session_01NuRnG4uPzbe6CpFENfV6d2
        2026-12-01 13:30:48 [info] [CCD] LocalSessions.setFocusedSession: sessionId=null
        2026-12-01 13:30:48 [info] [CCD] LocalSessions.setFocusedSession: sessionId=session_01NuRnG2QY6WrWC7YeeTett6
        2026-12-01 13:30:48 [info] handoff: publishing session_01NuRnG2QY6WrWC7YeeTett6
        """
        #expect(lastFocusedInLog(atClick) == phone)
        #expect(isFrontChat(phone, records: records, logTail: atClick))
        let after = atClick + """

        2026-12-01 13:31:53 [info] [CCD] LocalSessions.setFocusedSession: sessionId=null
        2026-12-01 13:31:53 [info] [CCD] LocalSessions.setFocusedSession: sessionId=local_468c1d48-9a0f-4b4c-bdb0-023f22c7d87d
        """
        #expect(!isFrontChat(phone, records: records, logTail: after))
    }

    // A desktop chat whose record holds the newest stamp is not in front while the log says a phone chat is.
    @Test func aDesktopChatIsNotOpenWhileTheLogSaysAPhoneChatIs() {
        let phoneInFront = "2026-12-01 13:39:17 [info] [CCD] LocalSessions.setFocusedSession: sessionId=session_phone"
        #expect(!isFrontChat("local_b", records: records, logTail: phoneInFront))
        #expect(isFrontChat("local_b", records: records, logTail: phoneInFront + "\n2026-12-01 13:40:00 [info] [CCD] LocalSessions.setFocusedSession: sessionId=local_b"))
        #expect(!isFrontChat("local_b", records: records, logTail: phoneInFront + "\n2026-12-01 13:40:00 [info] [CCD] LocalSessions.setFocusedSession: sessionId=null"))
        // No focus line in the tail (log just rolled over): the records decide, as before.
        #expect(isFrontChat("local_b", records: records, logTail: "2026-12-01 13:40:00 [info] something else"))
    }

    @Test func aButtonIsStillGoodOnlyWhileTheChatSaysTheSame() {
        let verdict: [String: Any] = ["isDone": false, "left": "l", "purpose": "p", "at": 20.0, "goAhead": "merge it"]
        let row: [String: Any] = ["phase": "idle", "userAt": 10.0, "verdict": verdict]
        let button = goAheadButtons(row, now: 30)[0]
        #expect(stillOffered(button, row: row, now: 30))
        #expect(!stillOffered(button, row: row.merging(["userAt": 25.0]) { $1 }, now: 30))
        #expect(!stillOffered(button, row: row.merging(["phase": "working"]) { $1 }, now: 30))
        var newer = verdict; newer["at"] = 22.0
        #expect(!stillOffered(button, row: row.merging(["verdict": newer]) { $1 }, now: 30))
        #expect(!stillOffered(button, row: nil, now: 30))
    }
}
