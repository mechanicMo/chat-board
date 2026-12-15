import Testing
@testable import ChatBoardCore

private func chat(_ id: String, _ kind: Kind, step: String = "", title: String? = nil) -> Chat {
    var made = Chat(id: id, localId: "local_" + id, title: title ?? id, kind: kind, line: "", activeAt: 0, focusedAt: 0)
    made.nextStep = step
    return made
}

private func text(_ chats: [Chat], unread: Set<String> = []) -> String {
    GroupSummary.parts(chats) { unread.contains($0.id) }.map(\.text).joined(separator: " ")
}

@Suite struct GroupSummaryTests {
    @Test func coversEveryChatInTheCard() {
        let chats = [chat("a", .yourMove, step: "try the app on a call"), chat("b", .question, step: "pick what to build first"),
                     chat("c", .ready), chat("d", .working), chat("e", .working)]
        #expect(text(chats) == "Pick what to build first. Try the app on a call. 1 ready to close. 2 working.")
    }

    @Test func unreadComesFirstAndOnlyItIsBright() {
        let chats = [chat("a", .question, step: "pick one"), chat("b", .yourMove, step: "measure the wall")]
        let parts = GroupSummary.parts(chats) { $0.id == "b" }
        #expect(parts == [.init("Measure the wall.", isUnread: true), .init("Pick one.", isUnread: false)])
    }

    @Test func fourStepsAllShowAndFiveShowThreeAndACount() {
        let steps = (1...5).map { chat("\($0)", .yourMove, step: "do step \($0)") }
        #expect(text(Array(steps.prefix(4))) == "Do step 1. Do step 2. Do step 3. Do step 4.")
        #expect(text(steps) == "Do step 1. Do step 2. Do step 3. 2 more waiting on you.")
    }

    @Test func aCardWithOnlyWorkingChatsStillSaysSo() {
        #expect(text([chat("a", .working), chat("b", .working)]) == "2 working.")
    }

    @Test func aChatThatSaidNothingIsNamedByItsTask() {
        #expect(text([chat("a", .question, title: "[side] recipe app - add search")]) == "Add search.")
    }

    private func row(_ verdict: [String: Any], userAt: Double = 1000) -> [String: Any] {
        ["phase": "idle", "userAt": userAt, "verdict": verdict]
    }

    @Test func theChatsOwnWordsWinThenTheStartOfWhatIsLeft() {
        #expect(nextStep(row(["at": 2000.0, "left": "Long text.", "nextStep": "pick a color"]), now: 3000) == "pick a color")
        #expect(nextStep(row(["at": 2000.0, "left": "Sam picks a color, then Claude ships it."]), now: 3000) == "Sam picks a color")
        #expect(nextStep(row(["at": 2000.0, "left": "Sam checks example.com; the rest is done."]), now: 3000) == "Sam checks example.com")
        #expect(nextStep(row(["at": 2000.0, "left": "Sam looks over every one of the pictures on the long page and says which to keep"]), now: 3000)
                == "Sam looks over every one of the pictures on the long page…")
    }

    @Test func anOldOrDoneReportIsNotUsed() {
        #expect(nextStep(row(["at": 500.0, "left": "x", "nextStep": "old"]), now: 3000) == "")
        #expect(nextStep(row(["at": 2000.0, "isDone": true, "left": "Shipped."]), now: 3000) == "")
        #expect(nextStep(nil) == "")
    }
}
