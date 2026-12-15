import Foundation

// BoardLayout: where everything sits on the board: sections (one per title tag), project groups, and loose chats, each in the
// person's order. Saved as ~/.claude/chat-hud/layout.json and written only by the app. Ids of chats that are closed
// or archived stay put, so a chat that comes back returns to its spot. Side sessions are never listed; they are drawn
// under their parent wherever it sits.
public enum Node: Hashable, Codable, Sendable {
    case section(String), group(String), chat(String)
}

// How big a chat or project card is drawn. Medium is today's size; low is 85% of it, high 30% bigger.
public enum Priority: String, Codable, CaseIterable, Sendable {
    case high, medium, low

    public var scale: Double {
        switch self {
        case .high: 1.3
        case .medium: 1
        case .low: 0.85
        }
    }

    public var label: String {
        switch self {
        case .high: "High"
        case .medium: "Medium"
        case .low: "Low"
        }
    }
}

// `pinned` is the band at the very top of the board: pinned chats and project cards, in the person's order, above
// everything else.
public enum Container: Hashable, Sendable {
    case top, section(String), group(String), pinned
}

public struct TagSection: Codable, Equatable, Sendable {
    public var id: String       // the tag's key, e.g. "work"
    public var name: String     // the tag as first written, e.g. "Work"
    public var items: [Node]    // groups and loose chats
    public var collapsed: Bool

    public init(id: String, name: String, items: [Node] = [], collapsed: Bool = false) {
        self.id = id
        self.name = name
        self.items = items
        self.collapsed = collapsed
    }
}

public struct ProjectGroup: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    // What the card holds, in the person's order: chats, and in a parent card other cards too (Mo, 2026-12-14). Two
    // levels at most: a card inside a parent holds only chats. Moves keeps that rule.
    public var items: [Node]
    // Made, renamed or added to by hand. Auto groups dissolve below two chats; manual ones stay until empty.
    public var isManual: Bool
    // The names this group had before the person renamed it. Chats are filed by the project in their title, so a
    // renamed group still collects the chats of the project it was made for (Mo, 2026-12-14). Optional, because a
    // layout.json saved before this has no key for it.
    public var formerNames: [String]?

    public init(id: String, name: String, chats: [String] = [], isManual: Bool = false, formerNames: [String]? = nil) {
        self.id = id
        self.name = name
        self.items = chats.map { .chat($0) }
        self.isManual = isManual
        self.formerNames = formerNames
    }

    public init(id: String, name: String, items: [Node], isManual: Bool = true) {
        self.init(id: id, name: name, isManual: isManual)
        self.items = items
    }

    // The chats directly in this card, not those in cards inside it.
    public var chats: [String] { items.compactMap { if case .chat(let id) = $0 { id } else { nil } } }
    public var subgroups: [String] { items.compactMap { if case .group(let id) = $0 { id } else { nil } } }

    private enum CodingKeys: String, CodingKey { case id, name, chats, items, isManual, formerNames }

    // `chats` is always written, the way it was before cards could hold cards; `items` only for a parent card.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        isManual = try values.decode(Bool.self, forKey: .isManual)
        formerNames = try values.decodeIfPresent([String].self, forKey: .formerNames)
        items = try values.decodeIfPresent([Node].self, forKey: .items)
            ?? values.decode([String].self, forKey: .chats).map { .chat($0) }
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encode(name, forKey: .name)
        try values.encode(chats, forKey: .chats)
        if !subgroups.isEmpty { try values.encode(items, forKey: .items) }
        try values.encode(isManual, forKey: .isManual)
        try values.encodeIfPresent(formerNames, forKey: .formerNames)
    }
}

public struct BoardLayout: Codable, Equatable, Sendable {
    public var top: [Node]
    public var sections: [String: TagSection]
    public var groups: [String: ProjectGroup]
    // Chats the person moved by hand. Auto-filing never moves these again.
    public var manual: Set<String>
    // The title each chat was last auto-filed under, so a rename can re-file it.
    public var filedAs: [String: String]
    // Chats and project cards the person set to high or low priority, keyed "chat:<id>" or "group:<id>".
    // Anything missing is medium.
    public var priorities: [String: Priority]
    // Project cards folded down to their summary on the board, by group id. Cards are open, showing their chats like a
    // section, unless listed here (Mo, 2026-11-14: open by default).
    public var folded: Set<String>
    // A parent chat's side chats, folded (true) or open (false) under it, by the parent's chat id. A parent missing
    // here uses the default: folded from three side chats up (Mo, 2026-11-24). See Family.
    public var families: [String: Bool]
    // Pinned chats and project cards, top to bottom, drawn above the rest of the board (Mo, 2026-12-01; cards too,
    // 2026-12-10). A pinned item sits only here, never also in a group or the top level, and only moves among the
    // other pinned items. A pinned card keeps its chats, and new chats of its project still file into it. New chats
    // land right below the last pinned item, because the top level starts there.
    public var pinned: [Node]

    public init(top: [Node] = [], sections: [String: TagSection] = [:], groups: [String: ProjectGroup] = [:],
                manual: Set<String> = [], filedAs: [String: String] = [:], priorities: [String: Priority] = [:],
                folded: Set<String> = [], families: [String: Bool] = [:], pinned: [Node] = []) {
        self.top = top
        self.sections = sections
        self.groups = groups
        self.manual = manual
        self.filedAs = filedAs
        self.priorities = priorities
        self.folded = folded
        self.families = families
        self.pinned = pinned
    }

    // A layout.json saved before priorities or folded cards existed has no key for them.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        top = try values.decode([Node].self, forKey: .top)
        sections = try values.decode([String: TagSection].self, forKey: .sections)
        groups = try values.decode([String: ProjectGroup].self, forKey: .groups)
        manual = try values.decode(Set<String>.self, forKey: .manual)
        filedAs = try values.decode([String: String].self, forKey: .filedAs)
        priorities = try values.decodeIfPresent([String: Priority].self, forKey: .priorities) ?? [:]
        folded = try values.decodeIfPresent(Set<String>.self, forKey: .folded) ?? []
        families = try values.decodeIfPresent([String: Bool].self, forKey: .families) ?? [:]
        // Saved before cards could be pinned, the list holds bare chat ids.
        if let nodes = try? values.decodeIfPresent([Node].self, forKey: .pinned) {
            pinned = nodes
        } else {
            pinned = (try values.decodeIfPresent([String].self, forKey: .pinned) ?? []).map { .chat($0) }
        }
    }

    static func priorityKey(_ node: Node) -> String? {
        switch node {
        case .chat(let id): "chat:" + id
        case .group(let id): "group:" + id
        case .section: nil
        }
    }

    public func priority(of node: Node) -> Priority {
        Self.priorityKey(node).flatMap { priorities[$0] } ?? .medium
    }

    public func items(in container: Container) -> [Node] {
        switch container {
        case .top: top
        case .section(let id): sections[id]?.items ?? []
        case .group(let id): groups[id]?.items ?? []
        case .pinned: pinned
        }
    }

    // Pinned itself, not just inside a pinned card.
    public func isPinned(_ chat: String) -> Bool { pinned.contains(.chat(chat)) }
    public func isPinned(group: String) -> Bool { pinned.contains(.group(group)) }

    // The parent card this card sits in, if any.
    public func parent(ofGroup id: String) -> String? { groups.values.first { $0.items.contains(.group(id)) }?.id }
    public func holdsCards(_ id: String) -> Bool { groups[id]?.subgroups.isEmpty == false }
    // In the pinned band, itself or through its parent card.
    public func isInPinnedBand(group id: String) -> Bool {
        isPinned(group: id) || parent(ofGroup: id).map { isPinned(group: $0) } == true
    }
    // Every chat in a card, those in the cards inside it included.
    public func allChats(inGroup id: String) -> [String] {
        (groups[id]?.items ?? []).flatMap { node -> [String] in
            switch node {
            case .chat(let chat): [chat]
            case .group(let inner): groups[inner]?.chats ?? []
            case .section: []
            }
        }
    }

    public func container(of node: Node) -> Container? {
        if pinned.contains(node) { return .pinned }
        if top.contains(node) { return .top }
        for (id, section) in sections where section.items.contains(node) { return .section(id) }
        for (id, group) in groups where group.items.contains(node) { return .group(id) }
        return nil
    }

    // Every chat id the layout has placed, wherever it is.
    public var placedChats: Set<String> {
        var ids = Set<String>()
        for node in top + sections.values.flatMap(\.items) + pinned { if case .chat(let id) = node { ids.insert(id) } }
        for group in groups.values { ids.formUnion(group.chats) }
        return ids
    }

    // Takes a node out of wherever it is. Removing a section or group drops only the reference, not its contents.
    public mutating func remove(_ node: Node) {
        top.removeAll { $0 == node }
        pinned.removeAll { $0 == node }
        for id in sections.keys { sections[id]!.items.removeAll { $0 == node } }
        for id in groups.keys { groups[id]!.items.removeAll { $0 == node } }
    }

    // Puts a node into a container before `before`, or at `index` (default the end) when `before` isn't there.
    public mutating func insert(_ node: Node, into container: Container, before: Node? = nil, at index: Int? = nil) {
        func position(_ list: [Node]) -> Int {
            if let before, let found = list.firstIndex(of: before) { return found }
            return min(index ?? list.count, list.count)
        }
        switch container {
        case .top:
            top.insert(node, at: position(top))
        case .section(let id):
            guard sections[id] != nil else { return }
            sections[id]!.items.insert(node, at: position(sections[id]!.items))
        case .group(let id):
            guard groups[id] != nil, node != .group(id) else { return }
            if case .section = node { return }
            groups[id]!.items.insert(node, at: position(groups[id]!.items))
        case .pinned:
            if case .section = node { return }
            pinned.insert(node, at: position(pinned))
        }
    }
}
