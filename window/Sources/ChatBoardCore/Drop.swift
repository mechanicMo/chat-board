import CoreGraphics
import Foundation

// Where a drag lands. The board reports every draggable thing it draws as a slot: its node, the container it sits in,
// and its frame in window space. A section's slot covers its whole panel. From the pointer's position this decides
// whether the dragged thing joins a card, makes a new group with a loose chat, or goes in between two things.
public struct DropSlot: Equatable, Sendable {
    public let node: Node
    public let container: Container
    public let frame: CGRect

    public init(node: Node, container: Container, frame: CGRect) {
        self.node = node
        self.container = container
        self.frame = frame
    }
}

public enum DropTarget: Equatable, Sendable {
    case into(String)                          // join this group
    case combine(String)                       // make a new group with this loose chat
    case combineCards(String)                  // make a new parent card holding this card and the dragged one
    case place(Container, before: Node?)       // go in this container, before this node (nil: at the end)
}

public enum Drop {
    // The smallest slot under the point: a row inside a section wins over the section's panel.
    public static func pick(at point: CGPoint, slots: [DropSlot]) -> Node? {
        slots.filter { $0.frame.contains(point) }
            .min { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }?
            .node
    }

    public static func target(for node: Node, at point: CGPoint, slots: [DropSlot], parents: Set<String> = [],
                              nested: Set<String> = []) -> DropTarget? {
        if pick(at: point, slots: slots) == node { return nil }
        let mine = slots.first { $0.node == node }
        var others = slots.filter { $0.node != node }
        // A dragged card sees cards as wholes, except that one without cards of its own can go between the things in
        // a parent card. Its own contents move with it, so they are never a place to land.
        var canNest = false
        if case .group(let id) = node {
            if mine?.frame.contains(point) == true { return nil }
            canNest = !parents.contains(id)
            others = others.filter { slot in
                guard case .group(let holder) = slot.container else { return true }
                return canNest && holder != id && (parents.contains(holder) || !slots.contains { $0.node == .group(holder) })
            }
        }
        // What a card dropped on the middle of another does: joins a parent card, or makes a new parent with it.
        func joinCard(_ id: String) -> DropTarget? {
            guard canNest else { return nil }
            return parents.contains(id) ? .into(id) : .combineCards(id)
        }

        // The thing after `slot` in its own container, top to bottom.
        func next(after slot: DropSlot) -> Node? {
            others.filter { $0.container == slot.container && $0.frame.minY > slot.frame.minY }
                .min { $0.frame.minY < $1.frame.minY }?.node
        }
        // In a container, before the first thing whose middle is below the pointer.
        func place(in container: Container) -> DropTarget {
            let below = others.filter { $0.container == container && $0.frame.midY > point.y }
                .min { $0.frame.minY < $1.frame.minY }
            return .place(container, before: below?.node)
        }

        if case .section = node { return place(in: .top) }
        // A pinned item goes only between other pinned items, wherever the pointer is, except that a pinned chat
        // dropped on the middle of another pinned chat makes a pinned group with it, and on a pinned card joins it.
        if mine?.container == .pinned {
            if case .chat = node,
               let under = others.filter({ $0.container == .pinned && $0.frame.contains(point) })
                   .min(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }) {
                let ratio = (point.y - under.frame.minY) / max(under.frame.height, 1)
                if case .chat(let id) = under.node, (0.3...0.7).contains(ratio) { return .combine(id) }
                if case .group(let id) = under.node, (0.25...0.75).contains(ratio) { return .into(id) }
            }
            if case .group = node,
               let under = others.first(where: { $0.container == .pinned && $0.frame.contains(point) }),
               case .group(let id) = under.node,
               (0.25...0.75).contains((point.y - under.frame.minY) / max(under.frame.height, 1)), let join = joinCard(id) {
                return join
            }
            return place(in: .pinned)
        }

        guard let under = others.filter({ $0.frame.contains(point) })
                .min(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }) else {
            // Outside everything: the top level, or on a project page the group being shown. A project page draws no
            // card for its group; on the board an open card does, and a chat dragged out of it goes to the top level.
            let shownPage = slots.first { slot in
                if case .group(let id) = slot.container { return !slots.contains { $0.node == .group(id) } }
                return false
            }
            if let shownPage { return place(in: shownPage.container) }
            return place(in: .top)
        }
        if case .section(let id) = under.node { return place(in: .section(id)) }
        let ratio = (point.y - under.frame.minY) / max(under.frame.height, 1)
        let isChat = { if case .chat = node { return true } else { return false } }()
        // Anything else dragged over the pinned items goes to the top of the rest of the board, right below them,
        // except a chat dropped on the middle of a pinned card, which joins that project.
        if under.container == .pinned {
            if case .group(let id) = under.node, (0.25...0.75).contains(ratio),
               isChat || (canNest && parents.contains(id)) { return .into(id) }
            return place(in: .top)
        }
        let inGroup = { if case .group = under.container { return true } else { return false } }()

        if case .group(let id) = under.node, (0.25...0.75).contains(ratio) {
            if isChat { return .into(id) }
            if !inGroup, let join = joinCard(id) { return join }
        }
        if isChat, !inGroup {
            if case .chat(let id) = under.node, (0.3...0.7).contains(ratio) { return .combine(id) }
        }
        // Two chats in the same card make a card inside it. A chat from elsewhere dropped there just joins the card.
        var pairs = false
        if isChat, case .chat(let id) = under.node, case .group(let holder) = under.container,
           mine?.container == under.container, !nested.contains(holder) {
            pairs = true
            if (0.3...0.7).contains(ratio) { return .combine(id) }
        }
        // Otherwise it goes beside what's under the pointer: before it from the top part, after it from the rest.
        // The top part is half the row when nothing can be joined, else the band above the join zone.
        let edge: Double
        if case .group = under.node { edge = isChat || (canNest && !inGroup) ? 0.25 : 0.5 }
        else { edge = isChat && !inGroup || pairs ? 0.3 : 0.5 }
        if ratio <= edge { return .place(under.container, before: under.node) }
        return .place(under.container, before: next(after: under))
    }

    // Carries a target out on the layout, through the same rules as the menus.
    public static func apply(_ layout: BoardLayout, _ node: Node, _ target: DropTarget, name: (String) -> String) -> BoardLayout {
        switch target {
        case .into(let group):
            return Moves.move(layout, node, to: .group(group), before: nil)
        case .combine(let other):
            guard case .chat(let id) = node else { return layout }
            return Moves.makeGroup(layout, dropping: id, onto: other, name: name(other))
        case .combineCards(let other):
            guard case .group(let id) = node else { return layout }
            return Moves.combine(layout, dropping: id, onto: other, name: name(other))
        case .place(let container, let before):
            return Moves.move(layout, node, to: container, before: before)
        }
    }
}
