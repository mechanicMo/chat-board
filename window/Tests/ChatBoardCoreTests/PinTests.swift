import CoreGraphics
import Foundation
import Testing
@testable import ChatBoardCore

private func chat(_ id: String, _ title: String, activeAt: Double = 0) -> Chat {
    Chat(id: id, localId: "local_" + id, title: title, kind: .yourMove, line: "", activeAt: activeAt, focusedAt: 0,
         parentLocalId: nil, folder: "")
}

// Pinned chats (Mo, 2026-12-01): their own band at the top, reordered only among themselves, and a new chat lands
// right under the last pinned one.
@Suite struct PinTests {
    @Test func aNewChatLandsRightUnderThePinnedChats() {
        let start = BoardLayout(top: [.chat("d")], pinned: [.chat("a"), .chat("b"), .chat("c")])
        let chats = [chat("a", "a"), chat("b", "b"), chat("c", "c"), chat("d", "d"), chat("new", "Untitled chat", activeAt: 9)]
        let layout = AutoFile.update(start, chats: chats)
        let drawn = Tree.build(layout, chats: chats)
        func id(_ entry: Tree.Entry) -> String {
            switch entry {
            case .chat(let chat, _): "chat:" + chat.id
            case .group(let card): "group:" + card.id
            }
        }
        let order = drawn.flatMap { top -> [String] in
            switch top {
            case .pinned(let entries): entries.map(id)
            case .entry(let entry): [id(entry)]
            case .section: []
            }
        }
        #expect(order == ["chat:a", "chat:b", "chat:c", "chat:new", "chat:d"])
        if case .pinned(let entries)? = drawn.first { #expect(entries.count == 3) } else { Issue.record("pinned block not first") }
    }

    @Test func pinningPullsAChatOutOfItsProjectToTheBottomOfThePinned() {
        let start = BoardLayout(top: [.group("g")], groups: ["g": ProjectGroup(id: "g", name: "orchard", chats: ["x", "y", "z"])],
                                pinned: [.chat("p")])
        let layout = Moves.pin(start, "y")
        #expect(layout.pinned == [.chat("p"), .chat("y")])
        #expect(layout.groups["g"]?.chats == ["x", "z"])
        #expect(layout.container(of: .chat("y")) == .pinned)
    }

    @Test func aPinnedChatStaysPinnedWhenRenamedToAnotherProject() {
        let start = BoardLayout(filedAs: ["a": "[BBM] garden - one"], pinned: [.chat("a")])
        let layout = AutoFile.update(start, chats: [chat("a", "[client] bakery - two")])
        #expect(layout.pinned == [.chat("a")])
        #expect(layout.top.isEmpty)
    }

    @Test func unpinningFilesTheChatLikeANewOne() {
        let start = BoardLayout(top: [.group("g"), .chat("loose")],
                                groups: ["g": ProjectGroup(id: "g", name: "orchard", chats: ["x", "y"])], pinned: [.chat("p"), .chat("o")])
        let chats = [chat("p", "[BBM] orchard - pinned"), chat("o", "untagged"), chat("x", "[BBM] orchard - x"),
                     chat("y", "[BBM] orchard - y"), chat("loose", "loose")]
        let reordered = Moves.move(start, .chat("p"), to: .pinned, before: nil)
        #expect(reordered.manual.contains("p"))
        let back = AutoFile.update(Moves.unpin(reordered, "p"), chats: chats)
        #expect(!back.manual.contains("p"))
        #expect(back.pinned == [.chat("o")])
        #expect(back.groups["g"]?.chats == ["p", "x", "y"])
        let loose = AutoFile.update(Moves.unpin(start, "o"), chats: chats)
        #expect(loose.top.first == .chat("o"))
    }

    @Test func pinnedChatsReorderOnlyAmongThemselves() {
        let start = BoardLayout(top: [.chat("d"), .group("g")], groups: ["g": ProjectGroup(id: "g", name: "g", chats: ["e", "f"])],
                                pinned: [.chat("a"), .chat("b"), .chat("c")])
        #expect(Moves.move(start, .chat("c"), to: .pinned, before: .chat("a")).pinned == [.chat("c"), .chat("a"), .chat("b")])
        // Out of the pinned band, or into it, by a move: refused.
        #expect(Moves.move(start, .chat("a"), to: .top, before: nil) == start)
        #expect(Moves.move(start, .chat("a"), to: .group("g"), before: nil) == start)
        #expect(Moves.move(start, .chat("d"), to: .pinned, before: nil) == start)
        #expect(Moves.move(start, .chat("e"), to: .pinned, before: .chat("b")) == start)
        #expect(Moves.makeGroup(start, dropping: "d", onto: "a", name: "x") == start)
        #expect(Moves.makeGroup(start, dropping: "a", onto: "d", name: "x") == start)
    }

    // Board drawn top to bottom: three pinned chats, then a loose chat and a card.
    private let slots: [DropSlot] = [
        DropSlot(node: .chat("a"), container: .pinned, frame: CGRect(x: 0, y: 0, width: 300, height: 40)),
        DropSlot(node: .chat("b"), container: .pinned, frame: CGRect(x: 0, y: 40, width: 300, height: 40)),
        DropSlot(node: .chat("c"), container: .pinned, frame: CGRect(x: 0, y: 80, width: 300, height: 40)),
        DropSlot(node: .chat("d"), container: .top, frame: CGRect(x: 0, y: 130, width: 300, height: 40)),
        DropSlot(node: .group("g"), container: .top, frame: CGRect(x: 0, y: 170, width: 300, height: 80)),
    ]

    @Test func aDraggedPinnedChatLandsOnlyAmongPinnedChats() {
        // Over a pinned chat's top half: before it.
        #expect(Drop.target(for: .chat("c"), at: CGPoint(x: 10, y: 45), slots: slots) == .place(.pinned, before: .chat("b")))
        // Dragged far down over the card: still the end of the pinned chats, never into the card.
        #expect(Drop.target(for: .chat("a"), at: CGPoint(x: 10, y: 210), slots: slots) == .place(.pinned, before: nil))
    }

    @Test func anUnpinnedChatDraggedOverThePinnedGoesJustBelowThem() {
        // d is already first below the pins, so it stays there (before the card).
        #expect(Drop.target(for: .chat("d"), at: CGPoint(x: 10, y: 60), slots: slots) == .place(.top, before: .group("g")))
        #expect(Drop.target(for: .group("g"), at: CGPoint(x: 10, y: 20), slots: slots) == .place(.top, before: .chat("d")))
    }

    @Test func aLayoutSavedBeforePinsLoadsWithNone() throws {
        let old = #"{"top":[],"sections":{},"groups":{},"manual":[],"filedAs":{}}"#
        let layout = try JSONDecoder().decode(BoardLayout.self, from: Data(old.utf8))
        #expect(layout.pinned.isEmpty)
    }

    // Project cards pin too (Mo, 2026-12-10): pins used to be chats only, so a pinned chat had to leave its project.
    @Test func aLayoutSavedWithChatIdsLoadsThemAsPinnedChatsAndSavesBack() throws {
        let old = #"{"top":[],"sections":{},"groups":{},"manual":[],"filedAs":{},"pinned":["a","b"]}"#
        let layout = try JSONDecoder().decode(BoardLayout.self, from: Data(old.utf8))
        #expect(layout.pinned == [.chat("a"), .chat("b")])
        var withCard = layout
        withCard.groups["g"] = ProjectGroup(id: "g", name: "orchard", chats: ["x"])
        withCard = Moves.pin(withCard, group: "g")
        let again = try JSONDecoder().decode(BoardLayout.self, from: JSONEncoder().encode(withCard))
        #expect(again.pinned == [.chat("a"), .chat("b"), .group("g")])
    }

    @Test func pinningACardTakesItAndItsChatsToTheBottomOfThePinned() {
        let start = BoardLayout(top: [.chat("d"), .group("g")],
                                groups: ["g": ProjectGroup(id: "g", name: "orchard", chats: ["x", "y"])], pinned: [.chat("p")])
        let layout = Moves.pin(start, group: "g")
        #expect(layout.pinned == [.chat("p"), .group("g")])
        #expect(layout.top == [.chat("d")])
        #expect(layout.groups["g"]?.chats == ["x", "y"])
        #expect(layout.groups["g"]?.isManual == true)
        #expect(layout.container(of: .group("g")) == .pinned)
        #expect(layout.container(of: .chat("x")) == .group("g"))
        #expect(layout.isPinned(group: "g") && !layout.isPinned("x"))
        #expect(Moves.pin(start, group: "missing") == start)

        let chats = [chat("p", "p"), chat("d", "d"), chat("x", "[BBM] orchard - x"), chat("y", "[BBM] orchard - y")]
        let drawn = Tree.build(layout, chats: chats)
        guard case .pinned(let entries)? = drawn.first, entries.count == 2, case .group(let card) = entries[1] else {
            Issue.record("the pinned band does not end with the card"); return
        }
        #expect(card.chats.map(\.id) == ["x", "y"])
    }

    @Test func aNewChatOfAPinnedProjectFilesIntoItsPinnedCard() {
        let start = Moves.pin(BoardLayout(top: [.group("g")],
                                          groups: ["g": ProjectGroup(id: "g", name: "orchard", chats: ["x", "y"])]), group: "g")
        let chats = [chat("x", "[BBM] orchard - x"), chat("y", "[BBM] orchard - y"), chat("new", "[BBM] orchard - new", activeAt: 9)]
        let layout = AutoFile.update(start, chats: chats)
        #expect(layout.groups["g"]?.chats == ["new", "x", "y"])
        #expect(layout.pinned == [.group("g")])
        #expect(layout.top.isEmpty)
    }

    @Test func aPinnedCardWithOneOpenChatStaysPinned() {
        let start = Moves.pin(BoardLayout(top: [.group("g")],
                                          groups: ["g": ProjectGroup(id: "g", name: "orchard", chats: ["x", "y"])]), group: "g")
        let layout = AutoFile.update(start, chats: [chat("x", "[BBM] orchard - x")])
        #expect(layout.pinned == [.group("g")])
        #expect(layout.groups["g"] != nil)
    }

    @Test func unpinningACardPutsItJustBelowThePinned() {
        let start = BoardLayout(top: [.chat("d")], groups: ["g": ProjectGroup(id: "g", name: "orchard", chats: ["x"])],
                                pinned: [.chat("p"), .group("g")])
        let layout = Moves.unpin(start, group: "g")
        #expect(layout.pinned == [.chat("p")])
        #expect(layout.top == [.group("g"), .chat("d")])
        #expect(layout.groups["g"]?.chats == ["x"])
        #expect(Moves.unpin(layout, group: "g") == layout)
    }

    @Test func pinnedCardsReorderOnlyAmongThePinned() {
        let start = BoardLayout(top: [.chat("d"), .group("h")],
                                groups: ["g": ProjectGroup(id: "g", name: "g", chats: ["x"]), "h": ProjectGroup(id: "h", name: "h", chats: ["y"])],
                                pinned: [.chat("p"), .group("g")])
        #expect(Moves.move(start, .group("g"), to: .pinned, before: .chat("p")).pinned == [.group("g"), .chat("p")])
        #expect(Moves.move(start, .group("g"), to: .top, before: nil) == start)
        #expect(Moves.move(start, .group("h"), to: .pinned, before: nil) == start)
        // A chat still moves into a pinned card, and out of it.
        #expect(Moves.move(start, .chat("d"), to: .group("g"), before: nil).groups["g"]?.chats == ["x", "d"])
        #expect(Moves.move(start, .chat("x"), to: .top, before: nil).top.last == .chat("x"))
    }

    @Test func aChatDroppedOnThePinnedCardJoinsItAndElsewhereGoesBelow() {
        let slots: [DropSlot] = [
            DropSlot(node: .chat("p"), container: .pinned, frame: CGRect(x: 0, y: 0, width: 300, height: 40)),
            DropSlot(node: .group("g"), container: .pinned, frame: CGRect(x: 0, y: 40, width: 300, height: 80)),
            DropSlot(node: .chat("d"), container: .top, frame: CGRect(x: 0, y: 130, width: 300, height: 40)),
        ]
        #expect(Drop.target(for: .chat("d"), at: CGPoint(x: 10, y: 80), slots: slots) == .into("g"))
        #expect(Drop.target(for: .chat("d"), at: CGPoint(x: 10, y: 45), slots: slots) == .place(.top, before: .chat("d")) ||
                Drop.target(for: .chat("d"), at: CGPoint(x: 10, y: 45), slots: slots) == .place(.top, before: nil))
        // The pinned card itself only lands among the pinned.
        #expect(Drop.target(for: .group("g"), at: CGPoint(x: 10, y: 150), slots: slots) == .place(.pinned, before: nil))
        #expect(Drop.target(for: .group("g"), at: CGPoint(x: 10, y: 5), slots: slots) == .place(.pinned, before: .chat("p")))
    }

    // Two pinned chats group into a pinned card (Mo, 2026-12-10: "I can't group two chats that are already pinned").
    @Test func twoPinnedChatsMakeAPinnedGroupWhereTheTargetWas() {
        let start = BoardLayout(top: [.chat("d")], pinned: [.chat("a"), .chat("b"), .chat("c")])
        let layout = Moves.makeGroup(start, dropping: "c", onto: "a", name: "orchard")
        guard case .group(let id)? = layout.pinned.first else { Issue.record("no pinned group first: \(layout.pinned)"); return }
        #expect(layout.pinned == [.group(id), .chat("b")])
        #expect(layout.groups[id]?.chats == ["a", "c"])
        #expect(layout.top == [.chat("d")])
        // A pinned chat with an unpinned one: still refused, either way round.
        #expect(Moves.makeGroup(start, dropping: "d", onto: "a", name: "x") == start)
        #expect(Moves.makeGroup(start, dropping: "a", onto: "d", name: "x") == start)
    }

    @Test func aPinnedChatJoinsAPinnedCardButNoUnpinnedOne() {
        let start = BoardLayout(top: [.group("h")],
                                groups: ["g": ProjectGroup(id: "g", name: "g", chats: ["x"]), "h": ProjectGroup(id: "h", name: "h", chats: ["y"])],
                                pinned: [.chat("p"), .group("g")])
        let joined = Moves.move(start, .chat("p"), to: .group("g"), before: nil)
        #expect(joined.pinned == [.group("g")])
        #expect(joined.groups["g"]?.chats == ["x", "p"])
        #expect(Moves.move(start, .chat("p"), to: .group("h"), before: nil) == start)
    }

    @Test func aPinnedChatDroppedOnAnotherPinnedChatsMiddleCombines() {
        let slots: [DropSlot] = [
            DropSlot(node: .chat("a"), container: .pinned, frame: CGRect(x: 0, y: 0, width: 300, height: 40)),
            DropSlot(node: .chat("b"), container: .pinned, frame: CGRect(x: 0, y: 40, width: 300, height: 40)),
            DropSlot(node: .group("g"), container: .pinned, frame: CGRect(x: 0, y: 80, width: 300, height: 80)),
            DropSlot(node: .chat("d"), container: .top, frame: CGRect(x: 0, y: 170, width: 300, height: 40)),
        ]
        #expect(Drop.target(for: .chat("a"), at: CGPoint(x: 10, y: 60), slots: slots) == .combine("b"))
        #expect(Drop.target(for: .chat("a"), at: CGPoint(x: 10, y: 120), slots: slots) == .into("g"))
        // The edges still reorder, and over an unpinned chat it is still the end of the pins.
        #expect(Drop.target(for: .chat("b"), at: CGPoint(x: 10, y: 3), slots: slots) == .place(.pinned, before: .chat("a")))
        #expect(Drop.target(for: .chat("a"), at: CGPoint(x: 10, y: 190), slots: slots) == .place(.pinned, before: nil))
        // A pinned card dropped on a pinned chat only reorders.
        #expect(Drop.target(for: .group("g"), at: CGPoint(x: 10, y: 20), slots: slots) == .place(.pinned, before: .chat("b")))
    }
}
