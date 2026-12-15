import Foundation

// What the person does to the layout by dragging or through a right-click menu. Anything they place by hand is
// marked so auto-filing leaves it alone afterwards. A move that isn't allowed returns the layout unchanged.
public enum Moves {
    // Sets how big a chat or project card is drawn. Medium is stored as nothing, so the file only lists exceptions.
    public static func setPriority(_ start: BoardLayout, _ node: Node, to priority: Priority) -> BoardLayout {
        guard let key = BoardLayout.priorityKey(node) else { return start }
        var layout = start
        layout.priorities[key] = priority == .medium ? nil : priority
        return layout
    }

    public static func move(_ start: BoardLayout, _ node: Node, to destination: Container, before: Node?) -> BoardLayout {
        var layout = start
        switch (node, destination) {
        case (.section, .top), (.group, .top), (.group, .section), (.group, .pinned), (.chat, _): break
        // Cards nest one level: a card that holds cards goes in no card, and nothing goes inside a nested card but chats.
        case (.group(let id), .group(let into)):
            guard id != into, !start.holdsCards(id), start.parent(ofGroup: into) == nil else { return start }
        default: return start
        }
        switch destination {
        case .top: break
        case .section(let id): guard layout.sections[id] != nil else { return start }
        case .group(let id): guard layout.groups[id] != nil else { return start }
        case .pinned: break
        }
        if before == node { return start }
        // Pinned items move only among pinned items or into a pinned card, and nothing joins the pinned band by a
        // move: pinning is its own action. Any chat can still join a pinned card.
        if start.container(of: node) == .pinned {
            let staysPinned: Bool
            switch destination {
            case .pinned: staysPinned = true
            case .group(let id): staysPinned = start.isInPinnedBand(group: id)
            default: staysPinned = false
            }
            if !staysPinned { return start }
        } else if destination == .pinned { return start }
        layout.remove(node)
        layout.insert(node, into: destination, before: before)
        switch node {
        case .chat(let id): layout.manual.insert(id)
        case .group(let id): layout.groups[id]?.isManual = true
        case .section: break
        }
        if case .group(let id) = destination { layout.groups[id]?.isManual = true }
        return layout
    }

    // Pins a chat: it leaves its project or spot and goes to the bottom of the pinned items, just above the rest.
    public static func pin(_ start: BoardLayout, _ chat: String) -> BoardLayout {
        guard !start.isPinned(chat) else { return start }
        var layout = start
        layout.remove(.chat(chat))
        layout.pinned.append(.chat(chat))
        return layout
    }

    // Pins a project card with its chats (Mo, 2026-12-10). Pinning is a choice, so the card counts as made by hand
    // and stays until none of its chats are open, even if it drops to one chat.
    public static func pin(_ start: BoardLayout, group: String) -> BoardLayout {
        guard start.groups[group] != nil, !start.isPinned(group: group) else { return start }
        var layout = start
        layout.remove(.group(group))
        layout.pinned.append(.group(group))
        layout.groups[group]!.isManual = true
        return layout
    }

    // Unpins a project card. It goes to the top of the rest of the board, right under the pinned items.
    public static func unpin(_ start: BoardLayout, group: String) -> BoardLayout {
        guard start.isPinned(group: group) else { return start }
        var layout = start
        layout.remove(.group(group))
        layout.insert(.group(group), into: .top, at: 0)
        return layout
    }

    // Unpins a chat. It is left unplaced, so the next AutoFile pass files it like a new chat: the top of its project's
    // card, else the top of the board, right under the pinned chats.
    public static func unpin(_ start: BoardLayout, _ chat: String) -> BoardLayout {
        guard start.isPinned(chat) else { return start }
        var layout = start
        layout.pinned.removeAll { $0 == .chat(chat) }
        layout.filedAs[chat] = nil
        // Reordering among the pins marks a chat hand-placed; unpinned, it files and groups on its own again.
        layout.manual.remove(chat)
        return layout
    }

    // Dropping one loose chat onto another: both go into a new group where the target was. Two pinned chats make a
    // pinned group (Mo, 2026-12-10); a pinned and an unpinned chat never combine. Inside a card the new one is made
    // within it (Mo, 2026-12-14), unless that card already sits in another: cards nest one level.
    public static func makeGroup(_ start: BoardLayout, dropping: String, onto: String, name: String) -> BoardLayout {
        guard dropping != onto, let place = start.container(of: .chat(onto)) else { return start }
        var layout = start
        if case .group(let holder) = place {
            guard start.parent(ofGroup: holder) == nil, start.container(of: .chat(dropping)) == place else { return start }
            layout.groups[holder]!.isManual = true
        } else if (place == .pinned) != start.isPinned(dropping) { return start }
        let id = "g-" + UUID().uuidString.lowercased()
        layout.insert(.group(id), into: place, before: .chat(onto))
        layout.remove(.chat(onto))
        layout.remove(.chat(dropping))
        layout.groups[id] = ProjectGroup(id: id, name: name, chats: [onto, dropping], isManual: true)
        layout.manual.formUnion([onto, dropping])
        return layout
    }

    // Dropping one card onto another: both go into a new parent card where the target was (Mo, 2026-12-14). Neither may
    // hold cards already or, for the target, sit in one; pinned and unpinned cards never combine.
    public static func combine(_ start: BoardLayout, dropping: String, onto: String, name: String) -> BoardLayout {
        guard dropping != onto, start.groups[dropping] != nil, start.groups[onto] != nil,
              !start.holdsCards(dropping), !start.holdsCards(onto),
              let place = start.container(of: .group(onto)) else { return start }
        if case .group = place { return start }
        if (place == .pinned) != start.isPinned(group: dropping) { return start }
        var layout = start
        let id = "g-" + UUID().uuidString.lowercased()
        layout.insert(.group(id), into: place, before: .group(onto))
        layout.remove(.group(onto))
        layout.remove(.group(dropping))
        layout.groups[id] = ProjectGroup(id: id, name: name, items: [.group(onto), .group(dropping)])
        layout.groups[onto]!.isManual = true
        layout.groups[dropping]!.isManual = true
        return layout
    }

    // Changes only what the card is called. Chat titles stay as they are, and the old names keep collecting chats.
    public static func rename(_ start: BoardLayout, group: String, to name: String) -> BoardLayout {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let old = start.groups[group], old.name != trimmed else { return start }
        var layout = start
        let former = (old.formerNames ?? []) + [old.name]
        var seen = Set([TitleParse.key(trimmed)])
        layout.groups[group]!.formerNames = former.filter { seen.insert(TitleParse.key($0)).inserted }
        layout.groups[group]!.name = trimmed
        layout.groups[group]!.isManual = true
        return layout
    }

    // Breaks a group up where it stands. Cards inside a parent card stay whole. Its chats count as placed by hand, so they don't regroup on their own.
    public static func ungroup(_ start: BoardLayout, _ group: String) -> BoardLayout {
        guard let old = start.groups[group], let place = start.container(of: .group(group)) else { return start }
        var layout = start
        for node in old.items { layout.insert(node, into: place, before: .group(group)) }
        layout.remove(.group(group))
        layout.groups[group] = nil
        layout.folded.remove(group)
        layout.manual.formUnion(old.chats)
        return layout
    }

    public static func toggleCollapsed(_ start: BoardLayout, section: String) -> BoardLayout {
        guard start.sections[section] != nil else { return start }
        var layout = start
        layout.sections[section]!.collapsed.toggle()
        return layout
    }

    // Folds a project card down to its summary on the board, or opens it back up.
    public static func toggleExpanded(_ start: BoardLayout, group: String) -> BoardLayout {
        guard start.groups[group] != nil else { return start }
        var layout = start
        if layout.folded.contains(group) { layout.folded.remove(group) } else { layout.folded.insert(group) }
        return layout
    }
}
