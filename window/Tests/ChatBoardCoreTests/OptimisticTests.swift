import Testing
@testable import ChatBoardCore

private func chat(_ id: String, _ title: String, parent: String? = nil) -> Chat {
    Chat(id: id, localId: "local_" + id, title: title, kind: .yourMove, line: "", activeAt: 0, focusedAt: 0,
         parentLocalId: parent.map { "local_" + $0 })
}

// One refresh of the board: files the chats, then draws them, the way BoardModel.reload does.
private func refresh(_ layout: inout BoardLayout, _ chats: [Chat], _ steps: Optimistic) -> [Tree.TopEntry] {
    let filed = steps.filed(chats)
    layout = AutoFile.update(layout, chats: filed, leaving: steps.leaving)
    return Tree.build(layout, chats: steps.shown(filed))
}

@Suite struct OptimisticTests {
    static let card = [chat("a", "[work] orchard - pick"), chat("b", "[work] orchard - water"), chat("z", "Untitled")]

    @Test func anArchivedChatGoesAtOnceAndComesBackToTheSameCardWhenItFails() {
        var layout = BoardLayout()
        var steps = Optimistic()
        let before = refresh(&layout, Self.card, steps)
        let saved = layout
        steps.startArchive(Self.card[0], chats: Self.card, layout: layout)
        let during = refresh(&layout, Self.card, steps)
        #expect(Tree.place(of: "a", in: during) == nil)
        #expect(Tree.place(of: "b", in: during)?.cardName == "orchard")
        #expect(layout == saved)
        steps.failArchive("a", layout: &layout)
        #expect(refresh(&layout, Self.card, steps) == before)
        #expect(layout == saved)
    }

    @Test func sideChatsOfAnArchivedParentStayOnTheBoard() {
        let chats = [chat("mom", "[work] orchard - a"), chat("kid", "[work] orchard - b", parent: "mom"),
                     chat("baby", "[work] orchard - c", parent: "kid")]
        var layout = BoardLayout()
        var steps = Optimistic()
        let before = refresh(&layout, chats, steps)
        let saved = layout
        steps.startArchive(chats[0], chats: chats, layout: layout)
        let during = refresh(&layout, chats, steps)
        #expect(Tree.place(of: "mom", in: during) == nil)
        #expect(Tree.place(of: "kid", in: during) == Place())       // on its own, in no new card with the leaving parent
        #expect(Tree.place(of: "baby", in: during)?.isChild == true)
        steps.failArchive("mom", layout: &layout)
        #expect(refresh(&layout, chats, steps) == before)
        #expect(layout == saved)
    }

    @Test func aDetachedChatMovesAtOnceAndGoesBackUnderItsParentWhenItFails() {
        let chats = Self.card + [chat("kid", "[work] orchard - prune", parent: "z")]
        var layout = BoardLayout()
        var steps = Optimistic()
        let before = refresh(&layout, chats, steps)
        let saved = layout
        steps.startDetach(chats[3], layout: layout)
        let during = refresh(&layout, chats, steps)
        #expect(Tree.place(of: "kid", in: during)?.cardName == "orchard")
        #expect(Tree.place(of: "kid", in: during)?.isChild == false)
        steps.failDetach("local_kid", layout: &layout)
        #expect(refresh(&layout, chats, steps) == before)
        #expect(layout == saved)
    }

    @Test func aStepIsForgottenOnceClaudeShowsIt() {
        var steps = Optimistic()
        let kid = chat("kid", "x", parent: "z")
        steps.startArchive(Self.card[0], chats: Self.card + [kid], layout: BoardLayout())
        steps.startDetach(kid, layout: BoardLayout())
        let waiting = steps.settle(Self.card + [kid], now: 1_000_000)
        #expect(waiting.archives.isEmpty && waiting.detaches.isEmpty)
        #expect(steps.archives.count == 1 && steps.detaches.count == 1)
        _ = steps.settle([Self.card[1], Self.card[2], chat("kid", "x")], now: 1_000_000)
        #expect(steps == Optimistic())
    }

    // The wait for Claude's list starts at its answer, not at the click: opening a chat to reach its menu takes seconds.
    @Test func aStepClaudeNeverShowsRunsOutOfTimeOnlyAfterItsAnswer() {
        var steps = Optimistic()
        let kid = chat("kid", "x", parent: "z")
        let chats = Self.card + [kid]
        steps.startArchive(Self.card[0], chats: chats, layout: BoardLayout())
        steps.startDetach(kid, layout: BoardLayout())
        steps.archiveAnswered("a", at: 100_000)
        steps.detachAnswered("local_kid", at: 100_000)
        #expect(steps.settle(chats, now: 115_000).archives.isEmpty)
        let late = steps.settle(chats, now: 115_001)
        #expect(late.archives == ["a"] && late.detaches == ["local_kid"])
    }
}
