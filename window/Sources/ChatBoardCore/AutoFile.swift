import Foundation

// Files chats into project groups from their titles, so related tasks sit together without anyone sorting them.
// Runs on every refresh and is idempotent: a layout already up to date comes back unchanged.
//
// - The board has no tag sections (Mo, 2026-11-14: "just projects"). A layout saved with sections has each one
//   folded back onto the board where it stood, its cards and chats in the same order.
// - A new chat (or one renamed to another project) goes to the top of the group its project matches, else the top
//   of the board.
// - Loose chats in one place that share a project form a group, once there are two of them.
// - A group made this way dissolves back into loose chats when fewer than two of its chats are open. A group the
//   person made or changed stays until none of its chats are open.
// - Chats the person moved by hand are never moved again.
public enum AutoFile {
    // What decides where a chat is filed. A Claude Code chat: its title. A regular chat: its Claude project, written
    // the way a title would be, so "Daily" chats share a card. A regular chat outside any project files nowhere:
    // its name is whatever Claude made up, and a dash or colon in it must not read as a project.
    public static func filing(_ chat: Chat) -> String {
        guard chat.source == .chat else { return chat.title }
        guard let project = chat.claudeProject else { return "[chat] x" }
        let name = project.replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "[", with: " ")
            .replacingOccurrences(of: "]", with: " ")
        let key = TitleParse.key(name)
        return key.isEmpty ? "[chat] x" : "[chat] \(name.trimmingCharacters(in: .whitespaces)) - x"
    }

    // Regular chats this old when the board first sees them go to the bottom instead of the top: the first time
    // regular chats are listed there are dozens, and they must not bury the board's own order.
    public static let lateArrivalMs: Double = 24 * 60 * 60000

    // `regularKnown` is false until Claude's list of regular chats has been read once: until then a group's regular
    // chats count as still open, so a card of them isn't broken up on every launch or while the list can't be read.
    public static func update(_ start: BoardLayout, chats: [Chat], priorOrder: [String] = [],
                              now: Double = Date().timeIntervalSince1970 * 1000, regularKnown: Bool = true,
                              leaving: Set<String> = []) -> BoardLayout {
        var layout = start
        flattenSections(&layout)
        let localIds = Set(chats.map(\.localId))
        // Side sessions are drawn under their parent, so only chats without an open parent are filed.
        let roots = chats.filter { chat in
            guard let parent = chat.parentLocalId else { return true }
            return parent == chat.localId || !localIds.contains(parent)
        }
        let present = Set(roots.map(\.id))

        // A renamed chat that was auto-filed is filed again, but only when its project changed. Titles change
        // with every new task, and a new task in the same project must not make the chat jump.
        // Pinned chats stay pinned whatever they are renamed to.
        for chat in roots where !layout.manual.contains(chat.id) && !layout.isPinned(chat.id) {
            guard let filed = layout.filedAs[chat.id], filed != filing(chat) else { continue }
            if place(TitleParse.parse(filed)) != place(TitleParse.parse(filing(chat))) {
                layout.remove(.chat(chat.id))
            } else {
                layout.filedAs[chat.id] = filing(chat)
            }
        }

        // New chats go on top, so they are placed last-first to keep their order.
        let placed = layout.placedChats
        let rank = Dictionary(priorOrder.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        let unplaced = roots.filter { !placed.contains($0.id) }.sorted { a, b in
            switch (rank[a.id], rank[b.id]) {
            case let (x?, y?): return x < y
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return a.activeAt > b.activeAt
            }
        }
        let isLate = { (chat: Chat) in chat.source == .chat && now - chat.activeAt > lateArrivalMs }
        for chat in unplaced.reversed() where !isLate(chat) {
            layout.insert(.chat(chat.id), into: home(for: chat, in: &layout), at: 0)
            layout.filedAs[chat.id] = filing(chat)
        }
        // Newest first, after everything already there.
        for chat in unplaced where isLate(chat) {
            let container = home(for: chat, in: &layout)
            layout.insert(.chat(chat.id), into: container)
            layout.filedAs[chat.id] = filing(chat)
        }
        for chat in roots where layout.filedAs[chat.id] == nil && !layout.manual.contains(chat.id) && !layout.isPinned(chat.id) {
            layout.filedAs[chat.id] = filing(chat)
        }

        // A chat on its way out (see Optimistic.swift) keeps its place and its card, but no new card forms around it.
        let titles = Dictionary(roots.filter { !leaving.contains($0.id) }.map { ($0.id, filing($0)) }, uniquingKeysWith: { first, _ in first })
        formGroups(&layout, titles: titles)
        var open = present
        if !regularKnown {
            for group in layout.groups.values { open.formUnion(group.chats.filter { $0.hasPrefix(ClaudeChats.idPrefix) }) }
        }
        dissolveGroups(&layout, present: open)
        return layout
    }

    // The part of a title that decides where a chat is filed.
    static func place(_ parsed: ParsedTitle) -> String? {
        parsed.project.map(TitleParse.key)
    }

    // Each section's cards and chats take the section's spot on the board, and the section goes.
    static func flattenSections(_ layout: inout BoardLayout) {
        guard !layout.sections.isEmpty || layout.top.contains(where: { if case .section = $0 { true } else { false } }) else { return }
        layout.top = layout.top.flatMap { node -> [Node] in
            if case .section(let id) = node { return layout.sections[id]?.items ?? [] }
            return [node]
        }
        layout.sections = [:]
    }

    // Where a newly filed chat goes: a matching group, else the top of the board.
    static func home(for chat: Chat, in layout: inout BoardLayout) -> Container {
        let parsed = TitleParse.parse(filing(chat))
        if let group = matchGroup(parsed.project, folder: chat.folder, preferring: nil, in: layout) {
            return .group(group)
        }
        return .top
    }

    // True when `short` is `long` or its first word or words: "orchard" covers "orchard games".
    static func covers(_ short: String, _ long: String) -> Bool {
        long == short || long.hasPrefix(short + " ")
    }

    // What a group was called before the person renamed it, for matching.
    static func former(_ group: ProjectGroup) -> [String] { (group.formerNames ?? []).map(TitleParse.key) }

    // A group that is on the board and whose name (now, or before a rename) matches the project, then one the project
    // extends, then one named like the chat's folder. Groups in the chat's own section win a tie.
    static func matchGroup(_ project: String?, folder: String, preferring section: String?, in layout: BoardLayout) -> String? {
        let shown = layout.groups.values.filter { layout.container(of: .group($0.id)) != nil }
        let ordered = shown.sorted { a, b in
            let inA = section.map { layout.container(of: .group(a.id)) == .section($0) } ?? false
            let inB = section.map { layout.container(of: .group(b.id)) == .section($0) } ?? false
            if inA != inB { return inA }
            // A parent card named like the project yields to a card that holds its chats.
            let parentA = layout.holdsCards(a.id), parentB = layout.holdsCards(b.id)
            return parentA != parentB ? parentB : a.id < b.id
        }
        let key = project.map(TitleParse.key)
        if let key {
            if let exact = ordered.first(where: { TitleParse.key($0.name) == key }) { return exact.id }
            if let renamed = ordered.first(where: { former($0).contains(key) }) { return renamed.id }
            if let extended = ordered.first(where: { covers(TitleParse.key($0.name), key) }) { return extended.id }
            if let renamed = ordered.first(where: { former($0).contains { covers($0, key) } }) { return renamed.id }
        }
        let folderKey = TitleParse.key(folder)
        if !folderKey.isEmpty, let byFolder = ordered.first(where: { TitleParse.key($0.name) == folderKey })
            ?? ordered.first(where: { former($0).contains(folderKey) }) {
            return byFolder.id
        }
        return nil
    }

    // In the top level and in each section, loose chats filed automatically that share a project become a group,
    // placed where the highest of them was and named the way that chat spells the project.
    static func formGroups(_ layout: inout BoardLayout, titles: [String: String]) {
        let containers: [Container] = [.top] + layout.sections.keys.sorted().map { .section($0) }
        for container in containers {
            var clusters: [(key: String, name: String, chats: [String])] = []
            for node in layout.items(in: container) {
                guard case .chat(let id) = node, !layout.manual.contains(id), let title = titles[id],
                      let project = TitleParse.parse(title).project else { continue }
                let key = TitleParse.key(project)
                if let index = clusters.firstIndex(where: { covers($0.key, key) || covers(key, $0.key) }) {
                    clusters[index].chats.append(id)
                    if key.count < clusters[index].key.count { clusters[index].key = key; clusters[index].name = project }
                } else {
                    clusters.append((key, project, [id]))
                }
            }
            for cluster in clusters where cluster.chats.count >= 2 {
                let id = "g-" + UUID().uuidString.lowercased()
                layout.insert(.group(id), into: container, before: .chat(cluster.chats[0]))
                // Removing a chat also takes it out of every group, so the group is filled only after.
                for chat in cluster.chats { layout.remove(.chat(chat)) }
                layout.groups[id] = ProjectGroup(id: id, name: cluster.name, chats: cluster.chats)
            }
        }
    }

    // Auto groups with fewer than two open chats break up in place; groups made by hand go once none are open.
    static func dissolveGroups(_ layout: inout BoardLayout, present: Set<String>) {
        // Cards inside a parent go first, so a parent is judged by what is left in it.
        for group in layout.groups.values.sorted(by: { !layout.holdsCards($0.id) && layout.holdsCards($1.id) }) {
            let open = layout.allChats(inGroup: group.id).filter(present.contains).count
            if group.isManual ? open > 0 : open >= 2 { continue }
            let where_ = layout.container(of: .group(group.id))
            if let where_, !group.isManual {
                for node in group.items { layout.insert(node, into: where_, before: .group(group.id)) }
            }
            layout.remove(.group(group.id))
            layout.groups[group.id] = nil
        }
    }
}
