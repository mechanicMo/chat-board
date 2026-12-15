import Foundation

// Where a chat sits on the board, so a chat that just moved can be shown and named. Mo, 2026-12-11: after "Detach to
// top level" the chat "just kind of disappears and reappears somewhere else". The board unfolds its section and card,
// scrolls to it, names the place in the notice, and tags the row "Moved here" (option B of the mockups).
public struct Place: Equatable, Sendable {
    public var sectionId: String? = nil
    public var sectionName: String? = nil
    public var cardId: String? = nil
    public var cardName: String? = nil
    public var parentCardId: String? = nil   // the card around that card, when it sits in one
    public var pinned = false
    public var isChild = false     // still drawn under a parent chat (a detach hasn't landed yet)

    public init(sectionId: String? = nil, sectionName: String? = nil, cardId: String? = nil, cardName: String? = nil,
                pinned: Bool = false, isChild: Bool = false) {
        self.sectionId = sectionId
        self.sectionName = sectionName
        self.cardId = cardId
        self.cardName = cardName
        self.pinned = pinned
        self.isChild = isChild
    }

    // How the notice names it: "into the bakery site card", "into Work", "to the pinned chats", "to the top of the board".
    public var phrase: String {
        if let cardName { return "into the \(cardName) card" }
        if pinned { return "to the pinned chats" }
        if let sectionName { return "into \(sectionName)" }
        return "to the top of the board"
    }
}

extension Tree {
    // Where the chat with `id` is drawn, or nil when the board doesn't show it.
    public static func place(of id: String, in tree: [TopEntry]) -> Place? {
        func find(_ entries: [Entry], _ base: Place) -> Place? {
            for entry in entries {
                switch entry {
                case .chat(let chat, let children):
                    if chat.id == id { return base }
                    if children.contains(where: { $0.id == id }) { var place = base; place.isChild = true; return place }
                case .group(let card):
                    var inside = base
                    inside.parentCardId = base.cardId
                    inside.cardId = card.id
                    inside.cardName = card.name
                    if let place = find(card.items, inside) { return place }
                }
            }
            return nil
        }
        for top in tree {
            switch top {
            case .section(let block):
                if let place = find(block.entries, Place(sectionId: block.id, sectionName: block.name)) { return place }
            case .entry(let entry):
                if let place = find([entry], Place()) { return place }
            case .pinned(let entries):
                if let place = find(entries, Place(pinned: true)) { return place }
            }
        }
        return nil
    }
}
