import CoreGraphics
import Foundation
import Testing
@testable import ChatBoardCore

// Cards inside a card, one level deep (Mo, 2026-12-14).
@Suite struct NestedCardTests {
    static func chat(_ id: String, _ title: String, _ kind: Kind = .working) -> Chat {
        Chat(id: id, localId: "l-" + id, title: title, kind: kind, line: "", activeAt: 1, focusedAt: 0)
    }

    // A parent card "P" holding cards "x" and "y" and a loose chat, then a plain card "z" and a loose chat.
    static let start = BoardLayout(
        top: [.group("P"), .group("z"), .chat("loose")],
        groups: ["P": ProjectGroup(id: "P", name: "Parent", items: [.group("x"), .chat("p1"), .group("y")]),
                 "x": ProjectGroup(id: "x", name: "orchard", chats: ["x1", "x2"], isManual: true),
                 "y": ProjectGroup(id: "y", name: "kiln", chats: ["y1"], isManual: true),
                 "z": ProjectGroup(id: "z", name: "harbor", chats: ["z1", "z2"])])
    static let chats = [chat("x1", "[w] orchard - a"), chat("x2", "[w] orchard - b"), chat("p1", "odd one"),
                        chat("y1", "[w] kiln - a", .question), chat("z1", "[w] harbor - a"), chat("z2", "[w] harbor - b"),
                        chat("loose", "hello")]

    // MARK: Moves

    @Test func combiningTwoCardsMakesAParentWhereTheTargetWas() throws {
        let flat = BoardLayout(top: [.group("a"), .chat("c"), .group("b")],
                               groups: ["a": ProjectGroup(id: "a", name: "a", chats: ["1", "2"]),
                                        "b": ProjectGroup(id: "b", name: "b", chats: ["3", "4"])])
        let made = Moves.combine(flat, dropping: "b", onto: "a", name: "Both")
        let parent = try #require(made.groups.values.first { $0.name == "Both" })
        #expect(parent.items == [.group("a"), .group("b")])
        #expect(parent.isManual)
        #expect(made.top == [.group(parent.id), .chat("c")])
    }

    @Test func nothingNestsDeeperThanOneLevel() {
        let s = Self.start
        #expect(Moves.move(s, .group("P"), to: .group("z"), before: nil) == s)
        #expect(Moves.move(s, .group("z"), to: .group("x"), before: nil) == s)
        #expect(Moves.combine(s, dropping: "P", onto: "z", name: "n") == s)
        #expect(Moves.combine(s, dropping: "z", onto: "P", name: "n") == s)
        #expect(Moves.combine(s, dropping: "z", onto: "x", name: "n") == s)
    }

    @Test func aCardJoinsAndLeavesAParent() {
        let joined = Moves.move(Self.start, .group("z"), to: .group("P"), before: .chat("p1"))
        #expect(joined.groups["P"]?.items == [.group("x"), .group("z"), .chat("p1"), .group("y")])
        #expect(joined.top == [.group("P"), .chat("loose")])
        let left = Moves.move(joined, .group("x"), to: .top, before: nil)
        #expect(left.top == [.group("P"), .chat("loose"), .group("x")])
        #expect(left.parent(ofGroup: "x") == nil)
    }

    @Test func ungroupingAParentKeepsItsCardsWhole() {
        let layout = Moves.ungroup(Self.start, "P")
        #expect(layout.top == [.group("x"), .chat("p1"), .group("y"), .group("z"), .chat("loose")])
        #expect(layout.groups["x"]?.chats == ["x1", "x2"])
        #expect(layout.groups["P"] == nil)
    }

    @Test func ungroupingANestedCardLeavesItsChatsInTheParent() {
        #expect(Moves.ungroup(Self.start, "x").groups["P"]?.items == [.chat("x1"), .chat("x2"), .chat("p1"), .group("y")])
    }

    @Test func aPinnedAndAnUnpinnedCardNeverCombine() {
        let pinned = Moves.pin(Self.start, group: "z")
        let bare = Moves.ungroup(pinned, "P")
        #expect(Moves.combine(bare, dropping: "x", onto: "z", name: "n") == bare)
        #expect(Moves.combine(bare, dropping: "z", onto: "x", name: "n") == bare)
    }

    @Test func pinningANestedCardTakesItOutOfItsParent() {
        let layout = Moves.pin(Self.start, group: "x")
        #expect(layout.pinned == [.group("x")])
        #expect(layout.groups["P"]?.items == [.chat("p1"), .group("y")])
    }

    // MARK: Saving

    @Test func aParentSurvivesSavingAndAnOldFileStillLoads() throws {
        let back = try JSONDecoder().decode(BoardLayout.self, from: JSONEncoder().encode(Self.start))
        #expect(back == Self.start)
        let old = Data(#"{"id":"g","name":"n","chats":["a","b"],"isManual":false}"#.utf8)
        #expect(try JSONDecoder().decode(ProjectGroup.self, from: old).items == [.chat("a"), .chat("b")])
    }

    // MARK: Filing

    @Test func aParentHoldingOnlyCardsStaysWhileAChatInThemIsOpen() {
        var layout = Self.start
        layout.groups["P"]!.items = [.group("x"), .group("y")]
        let after = AutoFile.update(layout, chats: Self.chats.filter { $0.id != "p1" })
        #expect(after.groups["P"]?.items == [.group("x"), .group("y")])
        #expect(AutoFile.update(after, chats: Self.chats.filter { $0.id != "p1" }) == after)
    }

    @Test func aParentGoesOnceNothingInItIsOpen() {
        let after = AutoFile.update(Self.start, chats: Self.chats.filter { ["z1", "z2", "loose"].contains($0.id) })
        #expect(after.groups.keys.sorted() == ["z"])
        #expect(after.top == [.group("z"), .chat("loose")])
    }

    @Test func aNewChatJoinsItsProjectsCardInsideTheParent() {
        let after = AutoFile.update(Self.start, chats: Self.chats + [Self.chat("x3", "[w] orchard - c")])
        #expect(after.groups["x"]?.chats == ["x3", "x1", "x2"])
    }

    @Test func aCardWithTheProjectsNameWinsOverAParentNamedTheSame() {
        var layout = Self.start
        layout.groups["P"]!.name = "orchard"
        let after = AutoFile.update(layout, chats: Self.chats + [Self.chat("x3", "[w] orchard - c")])
        #expect(after.container(of: .chat("x3")) == .group("x"))
    }

    // MARK: Drawing

    @Test func aParentCardCountsEveryChatInsideItAndDrawsItsCards() throws {
        guard case .entry(let entry)? = Tree.build(Self.start, chats: Self.chats).first, case .group(let card) = entry else {
            Issue.record("no parent card"); return
        }
        #expect(card.chats.map(\.id) == ["x1", "x2", "p1", "y1"])
        #expect(card.lead?.id == "y1")
        #expect(card.counts[.question] == 1)
        #expect(entry.cards.map(\.id) == ["P", "x", "y"])
        let place = try #require(Tree.place(of: "y1", in: Tree.build(Self.start, chats: Self.chats)))
        #expect(place.cardId == "y")
        #expect(place.parentCardId == "P")
    }

    // MARK: Dragging

    // P (0-300) holds x (40-140, one chat row) and p1 (150-190) and y (200-280); z (310-410, one chat row); loose.
    static let slots: [DropSlot] = [
        slot(.group("P"), .top, 0, 300), slot(.group("x"), .group("P"), 40, 100), slot(.chat("x1"), .group("x"), 80, 40),
        slot(.chat("p1"), .group("P"), 150, 40), slot(.group("y"), .group("P"), 200, 80),
        slot(.group("z"), .top, 310, 100), slot(.chat("z1"), .group("z"), 350, 40), slot(.chat("loose"), .top, 420, 40),
        slot(.group("w"), .top, 470, 100), slot(.chat("w1"), .group("w"), 510, 40),
    ]
    static func slot(_ node: Node, _ container: Container, _ y: Double, _ height: Double) -> DropSlot {
        DropSlot(node: node, container: container, frame: CGRect(x: 0, y: y, width: 300, height: height))
    }
    static func target(_ node: Node, _ y: Double) -> DropTarget? {
        Drop.target(for: node, at: CGPoint(x: 10, y: y), slots: slots, parents: ["P"], nested: ["x", "y"])
    }

    @Test func aCardOverTheMiddleOfAPlainCardCombinesEvenOverItsChats() {
        #expect(Self.target(.group("w"), 365) == .combineCards("z"))
        #expect(Self.target(.group("w"), 315) == .place(.top, before: .group("z")))
    }

    @Test func aCardOverAParentGoesBetweenItsThings() {
        #expect(Self.target(.group("z"), 145) == .into("P"))
        #expect(Self.target(.group("z"), 100) == .place(.group("P"), before: .chat("p1")))
        #expect(Self.target(.group("z"), 10) == .place(.top, before: .group("P")))
    }

    @Test func aParentOnlyMovesBesideOtherCards() {
        #expect(Self.target(.group("P"), 350) == .place(.top, before: .group("z")))
        #expect(Self.target(.group("P"), 380) == .place(.top, before: .chat("loose")))
        #expect(Self.target(.group("P"), 170) == nil)
    }

    // Mo, 2026-12-14: "if i drag one chat onto the other while inside an existing group".
    @Test func twoChatsInOneCardMakeACardInsideIt() throws {
        let slot = Self.slot
        let pair = [slot(.group("z"), .top, 0, 130), slot(.chat("z1"), .group("z"), 40, 40), slot(.chat("z2"), .group("z"), 80, 40),
                    slot(.chat("loose"), .top, 140, 40)]
        func target(_ id: String, _ y: Double, nested: Set<String> = []) -> DropTarget? {
            Drop.target(for: .chat(id), at: CGPoint(x: 10, y: y), slots: pair, nested: nested)
        }
        #expect(target("z2", 60) == .combine("z1"))
        #expect(target("z2", 45) == .place(.group("z"), before: .chat("z1")))
        #expect(target("z2", 65, nested: ["z"]) == .place(.group("z"), before: nil))
        #expect(target("loose", 65) == .place(.group("z"), before: .chat("z2")))

        let made = Moves.makeGroup(Self.start, dropping: "z2", onto: "z1", name: "n")
        let inner = try #require(made.groups.values.first { $0.name == "n" })
        #expect(made.groups["z"]?.items == [.group(inner.id)])
        #expect(inner.chats == ["z1", "z2"])
        // The card stays, and still collects its project's new chats.
        let after = AutoFile.update(made, chats: Self.chats + [Self.chat("z3", "[w] harbor - c")])
        #expect(after.groups["z"]?.items == [.chat("z3"), .group(inner.id)])
    }

    @Test func twoChatsInANestedCardNeverMakeAnother() {
        #expect(Moves.makeGroup(Self.start, dropping: "x2", onto: "x1", name: "n") == Self.start)
    }

    @Test func aChatJoinsANestedCard() {
        #expect(Self.target(.chat("loose"), 72) == .into("x"))
    }

    @Test func aNestedCardDraggedToBlankSpaceLeavesItsParent() {
        #expect(Self.target(.group("x"), 900) == .place(.top, before: nil))
    }

    // On the parent's own page its cards are drawn but it isn't, so blank space is still inside it.
    @Test func onAParentsPageAChatInANestedCardStaysInTheParent() {
        let page = Self.slots.filter { $0.node != .group("P") && $0.frame.maxY <= 300 }
        #expect(Drop.target(for: .chat("x1"), at: CGPoint(x: 10, y: 700), slots: page, parents: ["P"]) == .place(.group("P"), before: nil))
    }

    @Test func everyDropTheBoardOffersIsAMoveItAllows() {
        for node in Self.slots.map(\.node) where node != .chat("w1") && node != .group("w") {
            for y in stride(from: 5.0, to: 460, by: 5) {
                guard let target = Self.target(node, y) else { continue }
                if case .place(_, let before) = target, before == .group("w") { continue }
                let after = Drop.apply(Self.start, node, target, name: { _ in "n" })
                if case .combine = target { #expect(after != Self.start, "\(node) at \(y) offered a group that isn't made") }
                for group in after.groups.values where after.parent(ofGroup: group.id) != nil { #expect(group.subgroups.isEmpty) }
                #expect(after.placedChats == Self.start.placedChats)
                if case .combineCards = target { #expect(after != Self.start, "\(node) at \(y) offered a combine that does nothing") }
                if case .into(let id) = target { #expect(after.container(of: node) == .group(id), "\(node) at \(y)") }
            }
        }
    }

    // Folded, a parent card sums up the chats in the cards inside it too (GroupSummary).
    @Test func aFoldedParentSumsUpTheCardsInsideIt() throws {
        let entries = Tree.build(Self.start, chats: Self.chats).flatMap { top -> [Tree.Entry] in
            if case .entry(let entry) = top { [entry] } else { [] }
        }
        let parent = try #require(entries.flatMap(\.cards).first { $0.id == "P" })
        let parts = GroupSummary.parts(parent.chats) { _ in false }
        #expect(parts.map(\.text) == ["A.", "3 working."])     // y1's question, then x1, x2 and p1
    }

    // MARK: Undo

    // The board files the chats again on every undo; that mustn't take a parent card apart or bring one back empty.
    @Test func undoAndRedoCarryParentCardsThroughFiling() throws {
        let refile: (BoardLayout) -> BoardLayout = { AutoFile.update($0, chats: Self.chats, priorOrder: []) }
        let start = refile(Self.start)
        #expect(start.groups["P"]?.items == [.group("x"), .chat("p1"), .group("y")])
        let apart = refile(Moves.ungroup(start, "P"))
        #expect(apart.groups["P"] == nil)
        var history = LayoutHistory()
        history.record(start, name: "ungroup")
        let undone = history.undo(apart, refile: refile)
        #expect(try #require(undone).layout == start)
        let redone = history.redo(start, refile: refile)
        #expect(try #require(redone).layout == apart)
    }
}
