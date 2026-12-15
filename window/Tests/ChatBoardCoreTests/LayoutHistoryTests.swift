import Testing
@testable import ChatBoardCore

@Suite struct LayoutHistoryTests {
    private let start = BoardLayout(top: [.chat("a"), .chat("b"), .group("g")],
                                    groups: ["g": ProjectGroup(id: "g", name: "orchard", chats: ["c", "d"], isManual: true)])

    private func chat(_ id: String, _ title: String) -> Chat {
        Chat(id: id, localId: "local_" + id, title: title, kind: .ready, line: "", activeAt: 0, focusedAt: 0)
    }

    @Test func undoThenRedoGoesBackAndForthOneStepAtATime() throws {
        var history = LayoutHistory()
        let one = Moves.move(start, .chat("b"), to: .top, before: .chat("a"))
        history.record(start, name: "move")
        let two = Moves.ungroup(one, "g")
        history.record(one, name: "ungroup")
        let step1 = history.undo(two)
        let back = try #require(step1)
        #expect(back.layout == one && back.name == "ungroup")
        let step2 = history.undo(one)
        #expect(try #require(step2).layout == start)
        let step3 = history.undo(start)
        #expect(step3 == nil)
        let step4 = history.redo(start)
        #expect(try #require(step4).layout == one)
        let step5 = history.redo(one)
        let forward = try #require(step5)
        #expect(forward.layout == two && forward.name == "ungroup")
        #expect(!history.canRedo && history.canUndo)
    }

    @Test func aNewChangeEndsTheRedoLine() {
        var history = LayoutHistory()
        let one = Moves.pin(start, "a")
        history.record(start, name: "pin")
        _ = history.undo(one)
        #expect(history.canRedo)
        history.record(start, name: "move")
        #expect(!history.canRedo)
    }

    @Test func keepsOnlyTheNewestStepsUpToTheLimit() {
        var history = LayoutHistory()
        for n in 0..<130 { history.record(BoardLayout(top: [.chat("\(n)")]), name: "move") }
        #expect(history.undos.count == 100)
        #expect(history.undos.first?.layout.top == [.chat("30")])
        #expect(history.undos.last?.layout.top == [.chat("129")])
    }

    @Test func foldsStayAsTheyAreNow() throws {
        var history = LayoutHistory()
        history.record(start, name: "move")
        let now = Moves.toggleExpanded(Moves.move(start, .chat("b"), to: .top, before: .chat("a")), group: "g")
        let step6 = history.undo(now)
        let back = try #require(step6).layout
        #expect(back.top == start.top)
        #expect(back.folded == ["g"])
    }

    @Test func aCardBroughtBackIsFoldedAsItWas() throws {
        var history = LayoutHistory()
        let folded = Moves.toggleExpanded(start, group: "g")
        history.record(folded, name: "ungroup")
        let step7 = history.undo(Moves.ungroup(folded, "g"))
        #expect(try #require(step7).layout == folded)
    }

    @Test func aChatThatArrivedSinceStaysOnTheBoard() throws {
        var history = LayoutHistory()
        let chats = [chat("a", "x"), chat("b", "y"), chat("c", "z"), chat("d", "w")]
        let before = AutoFile.update(start, chats: chats)
        history.record(before, name: "move")
        let later = chats + [chat("new", "hello")]
        let now = AutoFile.update(Moves.move(before, .chat("b"), to: .top, before: .chat("a")), chats: later)
        #expect(now.placedChats.contains("new"))
        let step8 = history.undo(now) { AutoFile.update($0, chats: later) }
        let back = try #require(step8).layout
        #expect(back.top == [.chat("new")] + before.top)
    }

    @Test func aStepThatChangesNothingIsPassedOver() throws {
        var history = LayoutHistory()
        let one = Moves.pin(start, "a")
        history.record(start, name: "pin")
        history.record(one, name: "move")
        let step9 = history.undo(one)
        let back = try #require(step9)
        #expect(back.layout == start && back.name == "pin")
    }
}
