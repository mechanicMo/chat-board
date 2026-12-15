import Foundation

// Archive and "Detach to top level" are carried out by Claude, which takes a few seconds. The board draws the result
// at once and puts things back only when Claude says no, or never does it (Mo, 2026-12-14: "make my menu actions
// optimistic and only revert upon failure"). This holds what is on its way and what the board shows meanwhile.
public struct Optimistic: Equatable, Sendable {
    public struct Step: Equatable, Sendable {
        public let title: String
        // When Claude said it was done, in ms. Nil while it is still being carried out.
        public var answeredAt: Double? = nil
        // Chats this step gave a spot on the board that had none, taken out again if it fails.
        public var spots: Set<String> = []
    }

    // Claude's answer is only a claim until its own list shows it. This long after the answer, it counts as failed.
    public static let confirmMs: Double = 15_000

    public private(set) var archives: [String: Step] = [:]   // by chat id
    public private(set) var detaches: [String: Step] = [:]   // by local id

    public init() {}

    public var leaving: Set<String> { Set(archives.keys) }

    // Every chat as it will be filed once the steps land: a detached chat has no parent, and neither does a side chat
    // whose parent is being archived. A chat being archived is still in here, so its card and its spot are kept.
    public func filed(_ chats: [Chat]) -> [Chat] {
        guard !archives.isEmpty || !detaches.isEmpty else { return chats }
        let freed = self.freed(chats)
        return chats.map { chat in
            guard freed.contains(chat.id) else { return chat }
            var copy = chat
            copy.parentLocalId = nil
            return copy
        }
    }

    // The chats to draw: everything but the ones being archived.
    public func shown(_ chats: [Chat]) -> [Chat] {
        archives.isEmpty ? chats : chats.filter { archives[$0.id] == nil }
    }

    private func freed(_ chats: [Chat]) -> Set<String> {
        let parents = Set(chats.filter { archives[$0.id] != nil }.map(\.localId))
        return Set(chats.filter { chat in
            guard let parent = chat.parentLocalId else { return false }
            return detaches[chat.localId] != nil || parents.contains(parent)
        }.map(\.id))
    }

    // `chats` is Claude's own list and `layout` the board before the step.
    public mutating func startArchive(_ chat: Chat, chats: [Chat], layout: BoardLayout) {
        let before = freed(chats)
        archives[chat.id] = Step(title: chat.title)
        let spots = freed(chats).subtracting(before).subtracting(layout.placedChats)
        archives[chat.id]?.spots = spots
    }

    public mutating func startDetach(_ chat: Chat, layout: BoardLayout) {
        detaches[chat.localId] = Step(title: chat.title, spots: Set([chat.id]).subtracting(layout.placedChats))
    }

    public mutating func archiveAnswered(_ id: String, at now: Double) { archives[id]?.answeredAt = now }
    public mutating func detachAnswered(_ localId: String, at now: Double) { detaches[localId]?.answeredAt = now }

    // Puts a failed step back: forgets it, and takes the spots it handed out off the board.
    public mutating func failArchive(_ id: String, layout: inout BoardLayout) {
        Self.takeBack(archives.removeValue(forKey: id), &layout)
    }

    public mutating func failDetach(_ localId: String, layout: inout BoardLayout) {
        Self.takeBack(detaches.removeValue(forKey: localId), &layout)
    }

    private static func takeBack(_ step: Step?, _ layout: inout BoardLayout) {
        for id in step?.spots ?? [] {
            layout.remove(.chat(id))
            layout.filedAs[id] = nil
            layout.manual.remove(id)
        }
    }

    // Forgets every step Claude's own list now shows as done. Answers with the ones that ran out of time instead.
    public mutating func settle(_ chats: [Chat], now: Double) -> (archives: [String], detaches: [String]) {
        let open = Set(chats.map(\.id))
        let locals = Dictionary(chats.map { ($0.localId, $0) }, uniquingKeysWith: { first, _ in first })
        archives = archives.filter { open.contains($0.key) }
        detaches = detaches.filter { localId, _ in
            guard let parent = locals[localId]?.parentLocalId else { return false }
            return locals[parent] != nil
        }
        let late = { (step: Step) in step.answeredAt.map { now - $0 > Self.confirmMs } ?? false }
        return (archives.filter { late($0.value) }.map(\.key).sorted(), detaches.filter { late($0.value) }.map(\.key).sorted())
    }
}
