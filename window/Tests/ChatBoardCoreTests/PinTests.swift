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
        let start = BoardLayout(top: [.chat("d")], pinned: ["a", "b", "c"])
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
                                pinned: ["p"])
        let layout = Moves.pin(start, "y")
        #expect(layout.pinned == ["p", "y"])
        #expect(layout.groups["g"]?.chats == ["x", "z"])
        #expect(layout.container(of: .chat("y")) == .pinned)
    }

    @Test func aPinnedChatStaysPinnedWhenRenamedToAnotherProject() {
        let start = BoardLayout(filedAs: ["a": "[BBM] garden - one"], pinned: ["a"])
        let layout = AutoFile.update(start, chats: [chat("a", "[client] bakery - two")])
        #expect(layout.pinned == ["a"])
        #expect(layout.top.isEmpty)
    }

    @Test func unpinningFilesTheChatLikeANewOne() {
        let start = BoardLayout(top: [.group("g"), .chat("loose")],
                                groups: ["g": ProjectGroup(id: "g", name: "orchard", chats: ["x", "y"])], pinned: ["p", "o"])
        let chats = [chat("p", "[BBM] orchard - pinned"), chat("o", "untagged"), chat("x", "[BBM] orchard - x"),
                     chat("y", "[BBM] orchard - y"), chat("loose", "loose")]
        let reordered = Moves.move(start, .chat("p"), to: .pinned, before: nil)
        #expect(reordered.manual.contains("p"))
        let back = AutoFile.update(Moves.unpin(reordered, "p"), chats: chats)
        #expect(!back.manual.contains("p"))
        #expect(back.pinned == ["o"])
        #expect(back.groups["g"]?.chats == ["p", "x", "y"])
        let loose = AutoFile.update(Moves.unpin(start, "o"), chats: chats)
        #expect(loose.top.first == .chat("o"))
    }

    @Test func pinnedChatsReorderOnlyAmongThemselves() {
        let start = BoardLayout(top: [.chat("d"), .group("g")], groups: ["g": ProjectGroup(id: "g", name: "g", chats: ["e", "f"])],
                                pinned: ["a", "b", "c"])
        #expect(Moves.move(start, .chat("c"), to: .pinned, before: .chat("a")).pinned == ["c", "a", "b"])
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
}
