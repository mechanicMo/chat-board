import Testing
@testable import ChatBoardCore

private func chat(_ id: String, parent: String? = nil) -> Chat {
    Chat(id: id, localId: "local_" + id, title: id, kind: .yourMove, line: "", activeAt: 0, focusedAt: 0,
         parentLocalId: parent.map { "local_" + $0 })
}

@Suite struct RevealTests {
    static let layout = BoardLayout(
        top: [.chat("loose"), .section("work")],
        sections: ["work": TagSection(id: "work", name: "Work", items: [.group("g"), .chat("solo")])],
        groups: ["g": ProjectGroup(id: "g", name: "bakery site", chats: ["a", "b"])])

    @Test func namesTheCardItLandedIn() {
        let tree = Tree.build(Self.layout, chats: [chat("loose"), chat("solo"), chat("a"), chat("b")])
        let place = Tree.place(of: "b", in: tree)
        #expect(place == Place(sectionId: "work", sectionName: "Work", cardId: "g", cardName: "bakery site"))
        #expect(place?.phrase == "into the bakery site card")
    }

    @Test func namesTheSectionOrTheTop() {
        let tree = Tree.build(Self.layout, chats: [chat("loose"), chat("solo"), chat("a"), chat("b")])
        #expect(Tree.place(of: "solo", in: tree)?.phrase == "into Work")
        #expect(Tree.place(of: "loose", in: tree)?.phrase == "to the top of the board")
        #expect(Place(pinned: true).phrase == "to the pinned chats")
        #expect(Tree.place(of: "nowhere", in: tree) == nil)
    }

    // Until the detach lands, the chat is still drawn under its parent: not revealed yet.
    @Test func aChatStillUnderItsParentIsAChild() {
        let tree = Tree.build(Self.layout, chats: [chat("loose"), chat("solo"), chat("a"), chat("b"), chat("kid", parent: "loose")])
        #expect(Tree.place(of: "kid", in: tree)?.isChild == true)
        #expect(Tree.place(of: "loose", in: tree)?.isChild == false)
    }
}
