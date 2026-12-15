import Foundation
import Testing
@testable import ChatBoardCore

private func chat(_ id: String, _ title: String, folder: String = "") -> Chat {
    Chat(id: id, localId: "local_" + id, title: title, kind: .yourMove, line: "", activeAt: 0, focusedAt: 0,
         parentLocalId: nil, folder: folder)
}

// Renaming a group changes what its card is called, never where chats are filed (Mo, 2026-12-14).
@Suite struct RenameGroupTests {
    static let two = [chat("a", "[work] orchard - pick"), chat("b", "[work] orchard - paint")]

    // The group the board makes on its own, renamed to a name with no word in common.
    private func renamed(_ name: String = "Apple farm") throws -> (layout: BoardLayout, id: String) {
        let auto = AutoFile.update(BoardLayout(), chats: Self.two)
        let id = try #require(auto.groups.keys.first)
        #expect(auto.groups[id]?.name == "orchard")
        return (Moves.rename(auto, group: id, to: name), id)
    }

    @Test func newChatsOfTheProjectStillJoinTheRenamedGroup() throws {
        let (start, id) = try renamed()
        let layout = AutoFile.update(start, chats: Self.two + [chat("c", "[work] orchard - water"), chat("d", "[work] Orchard games - x")])
        #expect(Set(layout.groups[id]?.chats ?? []) == ["a", "b", "c", "d"])
        #expect(layout.groups.count == 1)
        #expect(layout.groups[id]?.name == "Apple farm")
    }

    @Test func chatsTitledWithTheNewNameJoinToo() throws {
        let (start, id) = try renamed()
        let layout = AutoFile.update(start, chats: Self.two + [chat("c", "[work] apple farm - water")])
        #expect(layout.groups[id]?.chats.contains("c") == true)
    }

    @Test func aChatOfAnotherProjectStaysOut() throws {
        let (start, id) = try renamed()
        let layout = AutoFile.update(start, chats: Self.two + [chat("c", "[work] mill - grind")])
        #expect(layout.groups[id]?.chats.contains("c") == false)
        #expect(layout.top.contains(.chat("c")))
    }

    @Test func renamingAChatInsideOnlyMovesItWhenItsProjectChanges() throws {
        let (start, id) = try renamed()
        let newTask = AutoFile.update(start, chats: [chat("a", "[work] orchard - something else"), Self.two[1]])
        #expect(newTask.groups[id]?.chats.contains("a") == true)
        let newProject = AutoFile.update(start, chats: [chat("a", "[work] mill - grind"), Self.two[1]])
        #expect(newProject.groups[id]?.chats == ["b"])
        #expect(newProject.top.contains(.chat("a")))
    }

    @Test func everyEarlierNameKeepsWorking() throws {
        let (start, id) = try renamed()
        let twice = Moves.rename(start, group: id, to: "Fruit")
        #expect(twice.groups[id]?.formerNames == ["orchard", "Apple farm"])
        let layout = AutoFile.update(twice, chats: Self.two + [chat("c", "[work] orchard - c"), chat("d", "[work] apple farm - d")])
        #expect(Set(layout.groups[id]?.chats ?? []) == ["a", "b", "c", "d"])
    }

    @Test func aGroupCalledThatNowWinsOverOneThatUsedToBe() throws {
        var (start, id) = try renamed()
        start.groups["z"] = ProjectGroup(id: "z", name: "orchard", chats: ["e"], isManual: true)
        start.top.append(.group("z"))
        let layout = AutoFile.update(start, chats: Self.two + [chat("e", "e"), chat("c", "[work] orchard - c")])
        #expect(layout.groups["z"]?.chats.contains("c") == true)
        #expect(layout.groups[id]?.chats.contains("c") == false)
    }

    @Test func anUnchangedOrBlankNameChangesNothing() throws {
        let auto = AutoFile.update(BoardLayout(), chats: Self.two)
        let id = try #require(auto.groups.keys.first)
        #expect(Moves.rename(auto, group: id, to: " orchard ") == auto)
        #expect(Moves.rename(auto, group: id, to: "  ") == auto)
    }

    @Test func aLayoutSavedBeforeThisLoadsAndTheNamesSurviveSaving() throws {
        let old = #"{"id":"g","name":"orchard","chats":["a"],"isManual":true}"#
        #expect(try JSONDecoder().decode(ProjectGroup.self, from: Data(old.utf8)).formerNames == nil)
        let (start, _) = try renamed()
        #expect(try JSONDecoder().decode(BoardLayout.self, from: JSONEncoder().encode(start)) == start)
    }
}
