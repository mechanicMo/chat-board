// Chat Board: one floating window listing every Claude Code chat with its status.
// It reads the Claude app's own chat records and the files the chat-hud mod writes in each chat,
// so it costs no tokens. Clicking opens a chat, dragging reorders, and Archive leaves a request
// that an open chat's mod hands to the app.

import AppKit
import ChatBoardCore
import SwiftUI

let home = FileManager.default.homeDirectoryForCurrentUser.path
// CHAT_BOARD_DEMO=<folder> reads made-up chats from <folder>/records and <folder>/share instead of the real ones,
// so screenshots can be taken without anyone's real chats in them. See demo/make-demo.py.
private let demoRoot = ProcessInfo.processInfo.environment["CHAT_BOARD_DEMO"]
private let recordsDir = demoRoot.map { $0 + "/records" } ?? home + "/Library/Application Support/Claude/claude-code-sessions"
let shareDir = demoRoot.map { $0 + "/share" } ?? home + "/.claude/chat-hud"
// Claude's own cache of the regular chat list (see ChatBoardCore/ClaudeChatCache.swift). A demo reads made-up rows
// from <folder>/claude-chats.json instead.
private let claudeCacheDir = home + "/Library/Application Support/Claude/IndexedDB/https_claude.ai_0.indexeddb.leveldb"

private func json(_ path: String) -> [String: Any]? {
    guard let data = FileManager.default.contents(atPath: path) else { return nil }
    return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
}

private func number(_ value: Any?) -> Double { (value as? NSNumber)?.doubleValue ?? 0 }

// Every chat record as it is on disk right now, with no cache: used where a stale answer would send a message to
// the wrong chat.
private func freshRecords() -> [[String: Any]] {
    var records: [[String: Any]] = []
    for case let relative as String in FileManager.default.enumerator(atPath: recordsDir) ?? NSEnumerator()
    where relative.hasSuffix(".json") && (relative as NSString).lastPathComponent.hasPrefix("local_") {
        if let record = json(recordsDir + "/" + relative), record["isArchived"] as? Bool != true { records.append(record) }
    }
    return records
}

// The last 256 KB of Claude's main.log: enough to hold its latest "setFocusedSession" line.
private func claudeLogTail() -> String {
    guard let handle = FileHandle(forReadingAtPath: home + "/Library/Logs/Claude/main.log") else { return "" }
    defer { try? handle.close() }
    let end = (try? handle.seekToEnd()) ?? 0
    try? handle.seek(toOffset: end > 262_144 ? end - 262_144 : 0)
    return String(decoding: (try? handle.readToEnd()) ?? Data(), as: UTF8.self)
}

private func mtime(_ path: String) -> Double {
    let attributes = try? FileManager.default.attributesOfItem(atPath: path)
    return (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
}

// The pinned band's gold. Blue edges belong to a folded card holding the current chat, so the two never look alike
// (Mo, 2026-12-14). Kept yellower than the orange of "your move". The label is darker on a light board, so it stays
// readable.
extension Color {
    static let pinnedGold = Color(nsColor: gold(dark: (0.90, 0.71, 0.20), light: (0.83, 0.61, 0.08)))
    static let pinnedGoldText = Color(nsColor: gold(dark: (0.95, 0.78, 0.32), light: (0.54, 0.38, 0.00)))

    private static func gold(dark: (CGFloat, CGFloat, CGFloat), light: (CGFloat, CGFloat, CGFloat)) -> NSColor {
        NSColor(name: nil) { appearance in
            let (red, green, blue) = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(red: red, green: green, blue: blue, alpha: 1)
        }
    }
}

extension Kind {
    var color: Color {
        switch self {
        case .question: .purple
        case .yourMove: .orange
        case .ready: .green
        case .working: Color(nsColor: .tertiaryLabelColor)
        case .quiet: Color(nsColor: .tertiaryLabelColor)
        }
    }
}

@MainActor
final class BoardModel: ObservableObject {
    @Published var chats: [Chat] = []
    // Chats archived in the last 24 hours, for the folded "Closed today" list at the bottom (see NeedsYou.swift).
    @Published private(set) var closed: [ClosedChat] = []
    @Published var closedOpen = false
    // The plan's usage limits from usage.json, which the mod writes; nil hides the readout (see UsageView.swift).
    @Published private(set) var usage: Usage?
    @Published var usageOpen = false
    private var usageModified: Double = -1
    // config.json's coldAfterMinutes: a purple or orange chat waiting this long gets its age marked.
    @Published private(set) var coldAfterMinutes = defaultColdAfterMinutes
    // Each open chat's transcript words and Claude's last reply, by chat id (see TranscriptIndex below).
    @Published private(set) var transcripts: [String: TranscriptText] = [:]
    private let transcriptIndex = TranscriptIndex()
    // `--hover <words>` in a snapshot (or CHAT_BOARD_HOVER in a demo run): the chat whose title holds these words
    // draws as if hovered, so the hover card can be looked at in a live window.
    var hoverPreview: String? = demoRoot == nil ? nil : ProcessInfo.processInfo.environment["CHAT_BOARD_HOVER"]
    // A chat that just moved (see ChatBoardCore/Reveal.swift): when it moved, by chat id. Its row wears a
    // "Moved here" tag, with a blue wash that fades, until the person opens the chat.
    @Published private(set) var movedHere: [String: Double] = [:]
    // The row the list scrolls to next; the list clears it once there.
    @Published var scrollTarget: String?
    // Detached chats waiting to show up on the board at their new spot: chat id -> give up after (ms).
    private var pendingReveal: [String: Double] = [:]
    // Sections, project groups and loose chats, as the board draws them (see ChatBoardCore/Tree.swift).
    @Published private(set) var tree: [Tree.TopEntry] = []
    // The project page being shown, or nil for the whole board.
    @Published private(set) var openGroupId: String?
    private(set) var layout = BoardLayout()
    private var layoutLoaded = false
    let notice = Notice(logPath: shareDir + "/board.log")

    private var recordCache: [String: (mtime: Double, record: [String: Any])] = [:]
    private var rowCache: [String: (mtime: Double, row: [String: Any])] = [:]
    // Archives and detaches Claude is still carrying out, drawn as done already (see ChatBoardCore/Optimistic.swift).
    private var optimistic = Optimistic()
    private var pendingRename: [String: (title: String, name: String, answeredAt: Double?)] = [:]   // by localId
    private var timer: Timer?
    private var configWasUnreadable = false
    private var phones = PhoneChatReader()

    // MARK: Regular Claude chats, and which kind the board lists

    // The selector at the top: regular Claude chats, Claude Code chats, or both (ChatBoardCore/ClaudeChats.swift).
    @Published private(set) var showing = Showing.saved(FileManager.default.contents(atPath: shareDir + "/view.json"))
    // Every regular chat Claude's cache lists, whatever the board is showing.
    private var claudeChats: [Chat] = []
    // Every chat of both kinds, whatever the board is showing.
    private var everyChat: [Chat] = []
    // True once the cache has been read, whether or not it could be understood. Snapshots wait for it.
    @Published private(set) var claudeChatsChecked = false
    // True once the cache has been read and understood since launch.
    private var claudeChatsKnown = false
    // The cache can't be read right now: the Chat view says so instead of looking empty.
    @Published private(set) var claudeChatsUnreadable = false
    // Regular chats the merged view leaves out, for the line at its bottom.
    @Published private(set) var quietCount = 0
    private let claudeReader = ClaudeChatReader()

    func show(_ which: Showing) {
        guard which != showing else { return }
        endSearch()
        goHome()
        showing = which
        try? FileManager.default.createDirectory(atPath: shareDir, withIntermediateDirectories: true)
        try? which.data.write(to: URL(fileURLWithPath: shareDir + "/view.json"), options: .atomic)
        reload(force: true)
    }

    // `--view <chat|code|both>` in a snapshot: draws that view without saving the choice.
    func preview(_ which: Showing) {
        showing = which
        reload(force: true)
    }

    init() {
        reload()
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.reload() }
        }
    }

    // The list can't tell us a drag started, so a held mouse button over the board stands in for one.
    // Redrawing the list mid-drag cancels the drag.
    var isPointerHeld: () -> Bool = { false }

    // Each chat's last real view, so Claude's jump to the next chat after an archive doesn't erase it.
    private var realViews: [String: Double] = [:]

    func reload(force: Bool = false) {
        if !force, isPointerHeld() { return }
        let manager = FileManager.default
        let usagePath = shareDir + "/usage.json"
        let usageAt = mtime(usagePath)
        if usageAt != usageModified {
            usageModified = usageAt
            usage = Usage.read(manager.contents(atPath: usagePath))
        }
        var records: [[String: Any]] = []
        if let walker = manager.enumerator(atPath: recordsDir) {
            for case let relative as String in walker where relative.hasSuffix(".json") && (relative as NSString).lastPathComponent.hasPrefix("local_") {
                let path = recordsDir + "/" + relative
                let modified = mtime(path)
                if let cached = recordCache[path], cached.mtime == modified {
                    records.append(cached.record)
                } else if let record = json(path) {
                    recordCache[path] = (modified, record)
                    records.append(record)
                }
            }
        }

        var rows: [String: [String: Any]] = [:]
        let rowsDir = shareDir + "/rows"
        for name in (try? manager.contentsOfDirectory(atPath: rowsDir)) ?? [] where name.hasSuffix(".json") {
            let path = rowsDir + "/" + name
            let modified = mtime(path)
            let id = String(name.dropLast(5))
            if let cached = rowCache[id], cached.mtime == modified {
                rows[id] = cached.row
            } else if let row = json(path) {
                rowCache[id] = (modified, row)
                rows[id] = row
            }
        }

        // Read every time, so an edit to the config takes effect without restarting the board.
        var list: [Chat] = []
        switch Config.privateFolders(atPath: shareDir + "/config.json", home: home) {
        case .unreadable:
            if !configWasUnreadable { notice.text = "config.json can't be read, so no chats are shown. Check its JSON." }
            configWasUnreadable = true
        case .list(let privateFolders):
            configWasUnreadable = false
            let archives = archiveTimes(records)
            // Phone chats have no record of their own: stand-ins built from their transcript and process.
            let recorded = Set(records.compactMap { $0["cliSessionId"] as? String })
            records += demoRoot == nil ? phones.records(rows: rows, recorded: recorded) : []
            list = records.compactMap { record in
                ChatBoardCore.chat(record: record, row: (record["cliSessionId"] as? String).flatMap { rows[$0] },
                                   privateFolders: privateFolders, archives: archives,
                                   remembered: (record["cliSessionId"] as? String).flatMap { realViews[$0] })
            }
            for chat in list { realViews[chat.id] = chat.viewedAt }
            let recentlyClosed = closedToday(records, privateFolders: privateFolders)
            if recentlyClosed != closed { closed = recentlyClosed }
        }
        transcriptIndex.refresh(ids: list.map(\.id)) { [weak self] read in
            if let self, read != self.transcripts { self.transcripts = read }
        }
        claudeReader.refresh { [weak self] read in
            guard let self else { return }
            let first = !self.claudeChatsChecked
            let changed = read.map { $0 != self.claudeChats } ?? false
            if let read { self.claudeChats = read; self.claudeChatsKnown = true }
            if self.claudeChatsUnreadable != (read == nil) { self.claudeChatsUnreadable = read == nil }
            if first { self.claudeChatsChecked = true }
            if first || changed { self.reload(force: true) }
        }
        // Regular chats ride along with the Claude Code ones from here on; an unreadable config still lists nothing.
        let everything = configWasUnreadable ? [] : list + claudeChats
        everyChat = everything
        let now = Date().timeIntervalSince1970 * 1000
        if !configWasUnreadable { settleSteps(now: now) }
        let filed = optimistic.filed(everything)
        fileNewChats(filed, now: now)
        // Only what is drawn leaves the archived chats out: filing without them would break up their cards.
        let present = optimistic.shown(filed)
        list = ClaudeChats.visible(present, showing: showing, layout: layout, now: now)
        let quiet = showing == .both ? present.filter { $0.source == .chat }.count - list.filter { $0.source == .chat }.count : 0
        if quiet != quietCount { quietCount = quiet }
        let limit = Config.coldAfterMinutes(from: FileManager.default.contents(atPath: shareDir + "/config.json"))
        if limit != coldAfterMinutes { coldAfterMinutes = limit }

        let saved = readOrder()
        let next = Board.arrange(list, order: saved)
        if let settled = Board.settledOrder(next, saved: saved) { writeOrder(settled) }
        if next != chats { chats = next }
        refreshLayout(list)
        revealMoved()
        // The tag stays until the person looks at the chat: a focus stamped after the move clears it.
        for chat in list where movedHere[chat.id] != nil && chat.focusedAt > (movedHere[chat.id] ?? 0) + 1500 {
            movedHere[chat.id] = nil
        }
        settleRenames()
    }

    // MARK: Sections and project groups

    private var layoutPath: String { shareDir + "/layout.json" }

    // Files new and renamed chats and saves the layout when that changed it. It is given every chat, shown or not,
    // so switching what the board lists never breaks up a card.
    // Skipped while no chats are listed (an unreadable config), so groups never dissolve over a passing error.
    private func fileNewChats(_ everything: [Chat], now: Double) {
        if !layoutLoaded {
            layoutLoaded = true
            if let data = FileManager.default.contents(atPath: layoutPath),
               let saved = try? JSONDecoder().decode(BoardLayout.self, from: data) {
                layout = saved
            }
        }
        if !everything.isEmpty {
            let updated = AutoFile.update(layout, chats: everything, priorOrder: readOrder(), now: now,
                                          regularKnown: claudeChatsKnown, leaving: optimistic.leaving)
            if updated != layout { layout = updated; saveLayout() }
        }
    }

    // Rebuilds what the board draws from the chats it is showing.
    private func refreshLayout(_ list: [Chat]) {
        let built = Tree.build(layout, chats: list)
        if built != tree { tree = built }
        if let open = openGroupId, openCard == nil { _ = open; openGroupId = nil }
    }

    private func saveLayout() {
        try? FileManager.default.createDirectory(atPath: shareDir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(layout) {
            try? data.write(to: URL(fileURLWithPath: layoutPath), options: .atomic)
        }
    }

    // Everything the person changes goes through here, and each change is a step for Undo unless `undo` is nil.
    private func apply(_ next: BoardLayout, undo name: String? = "change") {
        guard next != layout else { return }
        if let name { history.record(layout, name: name) }
        layout = next
        saveLayout()
        tree = Tree.build(layout, chats: chats)
    }

    // The Undo and Redo buttons in the header (see LayoutHistory).
    @Published private(set) var history = LayoutHistory()

    func undo() { step("Undid") { $0.undo($1, refile: $2) } }
    func redo() { step("Redid") { $0.redo($1, refile: $2) } }

    private func step(_ done: String,
                      _ take: (inout LayoutHistory, BoardLayout, (BoardLayout) -> BoardLayout) -> (layout: BoardLayout, name: String)?) {
        let order = readOrder()
        let result = take(&history, layout) { [everyChat, claudeChatsKnown, optimistic] saved in
            // With no chats listed (an unreadable config) filing would break up every card, as in fileNewChats.
            everyChat.isEmpty ? saved : AutoFile.update(saved, chats: optimistic.filed(everyChat), priorOrder: order,
                                                        regularKnown: claudeChatsKnown, leaving: optimistic.leaving)
        }
        guard let result else { return }
        apply(result.layout, undo: nil)
        if let open = openGroupId, layout.groups[open] == nil { openGroupId = nil }
        notice.text = "\(done): \(result.name)"
    }

    // Every card on the board, wherever it sits, each parent card followed by the cards in it.
    var cards: [Tree.Card] {
        tree.flatMap { top -> [Tree.Entry] in
            switch top {
            case .section(let block): block.entries
            case .entry(let entry): [entry]
            case .pinned(let entries): entries
            }
        }.flatMap(\.cards)
    }

    var openCard: Tree.Card? { openGroupId.flatMap { id in cards.first { $0.id == id } } }

    // The section an open card sits in, for the breadcrumb.
    var openSectionName: String? {
        guard let id = openGroupId, case .section(let section)? = layout.container(of: .group(id)) else { return nil }
        return layout.sections[section]?.name
    }

    // The parent card around the open card, for the breadcrumb.
    var openParent: (id: String, name: String)? {
        openGroupId.flatMap { layout.parent(ofGroup: $0) }.flatMap { id in layout.groups[id].map { (id, $0.name) } }
    }

    // True when a chat outside the open project is asking the person something.
    var questionElsewhere: Bool {
        guard let card = openCard else { return false }
        let inside = Set(card.chats.map(\.id))
        return chats.contains { $0.kind == .question && !inside.contains($0.id) }
    }

    func openProject(_ id: String) {
        endSearch()
        openGroupId = id
    }

    func goHome() { openGroupId = nil }

    func priority(of node: Node) -> Priority { layout.priority(of: node) }
    func setPriority(_ node: Node, to level: Priority) { apply(Moves.setPriority(layout, node, to: level), undo: "priority") }

    func toggleSection(_ id: String) { apply(Moves.toggleCollapsed(layout, section: id), undo: nil) }

    // A project card opened in place on the board (down arrow), as opposed to its own page (right arrow).
    func isExpanded(_ id: String) -> Bool { !layout.folded.contains(id) }
    func toggleExpanded(_ id: String) { apply(Moves.toggleExpanded(layout, group: id), undo: nil) }

    // A parent chat and its side chats, folded or open under it (Family).
    func family(_ parent: Chat, children: [Chat]) -> Family.Block { Family.block(parent, children: children, layout: layout) }
    private func sideChatCount(_ parentId: String) -> Int {
        Tree.children(of: chats)[chats.first { $0.id == parentId }?.localId ?? ""]?.count ?? 0
    }
    private func isFamilyFolded(_ parentId: String) -> Bool {
        Family.isFolded(parentId, childCount: sideChatCount(parentId), layout: layout)
    }
    func toggleFamily(_ parentId: String) {
        apply(Moves.toggleFamily(layout, parent: parentId, childCount: sideChatCount(parentId)), undo: nil)
    }
    private var claudeInFront: Bool { NSWorkspace.shared.frontmostApplication?.bundleIdentifier == AppDelegate.claude }

    // Pinned chats sit in their own band at the top of the board (Mo, 2026-12-01).
    func isPinned(_ chat: Chat) -> Bool { layout.isPinned(chat.id) }
    func pin(_ chat: Chat) { apply(Moves.pin(layout, chat.id), undo: "pin") }
    // Unpinned, a chat is filed again at once like a new chat: its project's card, else just below the pinned chats.
    func unpin(_ chat: Chat) {
        apply(AutoFile.update(Moves.unpin(layout, chat.id), chats: optimistic.filed(everyChat), priorOrder: readOrder(),
                              regularKnown: claudeChatsKnown, leaving: optimistic.leaving), undo: "unpin")
    }

    // Project cards pin too, with their chats (Mo, 2026-12-10). Unpinned, a card goes just below the pinned items.
    func isPinned(group id: String) -> Bool { layout.isPinned(group: id) }
    func pin(group id: String) { apply(Moves.pin(layout, group: id), undo: "pin") }
    func unpin(group id: String) { apply(Moves.unpin(layout, group: id), undo: "unpin") }

    func move(_ node: Node, to container: Container, before: Node?) {
        apply(Moves.move(layout, node, to: container, before: before), undo: "move")
    }

    // MARK: Dragging
    // The panel reports the mouse (see ClickThroughPanel), so a drag lives here rather than in a view: it survives
    // the project page switching back to the whole board while the button is still down.

    struct DragState: Equatable {
        var node: Node
        var point: CGPoint
        var label: String
        var target: DropTarget?
    }

    // Everything draggable on screen, in window space, reported by the views.
    var slots: [Node: DropSlot] = [:]
    @Published private(set) var drag: DragState?
    // The chat whose last reply is open as a card, reported by the list for the state file.
    var hoverCardId: String?
    // Clicks and open menus close the last reply and the tooltip (ChatRow.presses, ChatRow.isBusy).
    @Published private(set) var presses = 0
    @Published private(set) var isMenuOpen = false
    private var lastClickAt: CGPoint?

    func pressed() {
        presses += 1
        lastClickAt = NSEvent.mouseLocation
    }

    func menuChanged(open: Bool) {
        if isMenuOpen != open { isMenuOpen = open }
        lastClickAt = NSEvent.mouseLocation
    }

    var hasMovedSinceClick: Bool {
        guard let at = lastClickAt else { return true }
        return hypot(NSEvent.mouseLocation.x - at.x, NSEvent.mouseLocation.y - at.y) > 4
    }
    private var press: (node: Node, at: CGPoint)?
    private var homeHover: Date?

    private func label(_ node: Node) -> String {
        switch node {
        case .chat(let id): chats.first { $0.id == id }.map { TitleParse.parse($0.title).task } ?? ""
        case .group(let id): layout.groups[id]?.name ?? ""
        case .section(let id): layout.sections[id]?.name ?? ""
        }
    }

    func mousePressed(at point: CGPoint) {
        guard !isSearching, editingId == nil, !overUsage(point), let node = Drop.pick(at: point, slots: Array(slots.values)) else { press = nil; return }
        press = (node, point)
    }

    func mouseDragged(to point: CGPoint) {
        guard let press else { return }
        if drag == nil {
            guard hypot(point.x - press.at.x, point.y - press.at.y) > 6 else { return }
            drag = DragState(node: press.node, point: point, label: label(press.node), target: nil)
        }
        drag?.point = point
        drag?.target = dropTarget(for: press.node, at: point)
        // Held on the banner or breadcrumb for half a second, the board goes back to all chats and the drag goes on.
        let overHome = openGroupId != nil && hitsInWindow.contains { $0.key.hasPrefix("home") && $0.value.contains(point) }
        if !overHome { homeHover = nil; return }
        if homeHover == nil {
            let started = Date()
            homeHover = started
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self, self.homeHover == started, self.drag != nil else { return }
                self.homeHover = nil
                self.goHome()
            }
        }
    }

    private func dropTarget(for node: Node, at point: CGPoint) -> DropTarget? {
        Drop.target(for: node, at: point, slots: Array(slots.values), parents: Set(layout.groups.keys.filter(layout.holdsCards)),
                    nested: Set(layout.groups.values.flatMap(\.subgroups)))
    }

    // Puts two cards in a new parent card, with its name ready to type: the cards' own names say nothing about what
    // they have in common. Dropped on a parent card, a card just joins it.
    func combineCards(_ id: String, with other: String) {
        if layout.holdsCards(other) { move(.group(id), to: .group(other), before: nil); return }
        let before = Set(layout.groups.keys)
        apply(Moves.combine(layout, dropping: id, onto: other, name: "New group"), undo: "group")
        if let made = Set(layout.groups.keys).subtracting(before).first { renameGroup(made) }
    }

    // The cards this card can be combined with from its menu; none when it holds cards itself.
    func cardPartners(_ id: String) -> [(id: String, name: String)] {
        guard !layout.holdsCards(id) else { return [] }
        let mine = layout.parent(ofGroup: id)
        return cards.filter {
            $0.id != id && $0.id != mine && layout.parent(ofGroup: $0.id) == nil
                && layout.isPinned(group: $0.id) == layout.isPinned(group: id)
        }.map { ($0.id, $0.name) }
    }

    // True when the press was a drag, so the panel doesn't also treat it as a click.
    @discardableResult
    func mouseReleased(at point: CGPoint) -> Bool {
        defer { press = nil; drag = nil; homeHover = nil; lastClickAt = NSEvent.mouseLocation }
        guard let drag else { return false }
        if let target = dropTarget(for: drag.node, at: point) {
            if case .group(let id) = drag.node, case .combineCards(let other) = target {
                combineCards(id, with: other)
                return true
            }
            if case .chat(let id) = drag.node, case .combine(let other) = target {
                makeGroup(id, with: other)
                return true
            }
            apply(Drop.apply(layout, drag.node, target, name: { _ in "New group" }), undo: "move")
        }
        return true
    }

    // The other chats beside this one, loose or in the same card, which it can be grouped with by hand.
    func groupPartners(_ id: String) -> [Chat] {
        guard let here = layout.container(of: .chat(id)) else { return [] }
        if case .group(let holder) = here, layout.parent(ofGroup: holder) != nil { return [] }
        let ids = layout.items(in: here).compactMap { if case .chat(let other) = $0, other != id { other } else { nil } }
        return ids.compactMap { other in chats.first { $0.id == other } }
    }

    // Groups two chats by hand, named after their project when the title has one. Inside a card the project is that
    // card's own name already, so the new one starts as "New group" with its name ready to type.
    func makeGroup(_ id: String, with other: String) {
        if case .group? = layout.container(of: .chat(other)) {
            let before = Set(layout.groups.keys)
            apply(Moves.makeGroup(layout, dropping: id, onto: other, name: "New group"), undo: "group")
            if let made = Set(layout.groups.keys).subtracting(before).first { renameGroup(made) }
            return
        }
        let title = chats.first { $0.id == other }?.title ?? ""
        let name = TitleParse.parse(title).project ?? "New group"
        apply(Moves.makeGroup(layout, dropping: id, onto: other, name: name), undo: "group")
    }

    func ungroup(_ id: String) {
        if openGroupId == id { openGroupId = nil }
        apply(Moves.ungroup(layout, id), undo: "ungroup")
    }

    // The card's name (or the project page's) turns into a text field, the way a chat's title does (Mo, 2026-12-14).
    // Only the card's name changes: the chats inside keep their titles.
    func renameGroup(_ id: String) {
        guard let current = layout.groups[id]?.name else { return }
        if editingId != nil { commitRename() }
        endSearch()
        editText = current
        editingId = Self.groupEdit + id
        onEditChange(true)
    }

    private static let groupEdit = "group:"
    func isEditing(group id: String) -> Bool { editingId == Self.groupEdit + id }

    private func submitEdit(_ id: String, typed: String) {
        if id.hasPrefix(Self.groupEdit) {
            apply(Moves.rename(layout, group: String(id.dropFirst(Self.groupEdit.count)), to: typed), undo: "rename group")
        } else if let chat = chats.first(where: { $0.id == id }) {
            submitRename(chat, typed: typed)
        }
    }

    // Where the Move to menu can send a chat: each group and section with its name, plus the top level.
    var moveTargets: (groups: [(id: String, name: String)], sections: [(id: String, name: String)]) {
        let sectionOrder = layout.top.compactMap { if case .section(let id) = $0 { id } else { nil } }
        let sections = sectionOrder.compactMap { id in layout.sections[id].map { (id: id, name: $0.name) } }
        let groups = cards.map { card -> (id: String, name: String) in
            let parent = layout.parent(ofGroup: card.id).flatMap { layout.groups[$0]?.name }
            return (id: card.id, name: parent.map { "\($0) › \(card.name)" } ?? card.name)
        }
        return (groups, sections)
    }

    // The chat rows on screen, top to bottom: search results, the open project's chats, or the loose chats of the
    // board (a card shows its chats unless folded). Collapsed sections show none.
    var visibleChats: [Chat] {
        if isSearching { return shown }
        let layout = layout
        func rows(_ entry: Tree.Entry) -> [Chat] {
            switch entry {
            case .chat(let chat, let children): return Family.rows(Family.block(chat, children: children, layout: layout))
            case .group(let card): return layout.folded.contains(card.id) ? [] : card.items.flatMap(rows)
            }
        }
        if let card = openCard { return card.items.flatMap(rows) }
        return tree.flatMap { top -> [Chat] in
            switch top {
            case .section(let block): return block.collapsed ? [] : block.entries.flatMap(rows)
            case .entry(let entry): return rows(entry)
            case .pinned(let entries): return entries.flatMap(rows)
            }
        }
    }

    func container(of node: Node) -> Container? { layout.container(of: node) }

    func items(in container: Container) -> [Node] { layout.items(in: container) }

    func isUnread(_ card: Tree.Card) -> Bool { card.chats.contains { isUnread($0) } }

    // A section lights up when any chat in it is unread, with the dot in the most urgent unread chat's color.
    func unreadKind(_ block: Tree.SectionBlock) -> Kind? {
        let chats = block.entries.flatMap(\.chats)
        let unread = Set(chats.filter { isUnread($0) }.map(\.kind))
        return [Kind.question, .yourMove, .ready, .working].first { unread.contains($0) }
    }

    func holdsCurrent(_ card: Tree.Card) -> Bool { card.chats.contains { $0.id == currentId } }

    private func readOrder() -> [String] {
        guard let data = FileManager.default.contents(atPath: shareDir + "/order.json"),
              let order = try? JSONSerialization.jsonObject(with: data) as? [String] else { return [] }
        return order
    }

    // The chat just clicked shows as current at once; the app's own record takes over once it catches up.
    @Published private var clicked: (id: String, at: Date)?

    // Judged among every chat, listed or not: in the Chat view the regular chat read last isn't the chat in front
    // while Claude is showing a Claude Code chat.
    var currentId: String? { Board.currentId(everyChat, clicked: clicked) }

    func moveGroup(_ id: String, before target: String?) {
        guard let moved = Board.moveGroup(chats, id, before: target) else { return }
        chats = moved
        let showing = Set(chats.map(\.id))
        writeOrder(chats.map(\.id) + readOrder().filter { !showing.contains($0) })
    }

    private func writeOrder(_ order: [String]) {
        try? FileManager.default.createDirectory(atPath: shareDir, withIntermediateDirectories: true)
        if let data = try? JSONSerialization.data(withJSONObject: order) {
            FileManager.default.createFile(atPath: shareDir + "/order.json", contents: data)
        }
    }

    // Where each chat's row sits in the window, so a click caught by the panel can find its chat.
    var rowsInWindow: [String: CGRect] = [:]
    var controlsInWindow: [String: CGRect] = [:]
    // Cards ("group:<id>"), their right arrows ("open:<id>"), section headers ("section:<id>") and the ways home
    // ("home:<n>"), for the same reason.
    var hitsInWindow: [String: CGRect] = [:]

    private func overUsage(_ point: CGPoint) -> Bool {
        ["usage:toggle", "usage:panel"].contains { hitsInWindow[$0]?.contains(point) == true }
    }

    // True when the click landed on a chat and opened it.
    @discardableResult
    func click(at point: CGPoint) -> Bool {
        // A click inside the title being edited stays in the field; a click anywhere else saves it first.
        if let id = editingId {
            if (rowsInWindow[id] ?? hitsInWindow["editing:" + id])?.contains(point) == true { return false }
            commitRename()
        }
        // Rows report where they are even when the usage panel covers them or they are scrolled up behind the header,
        // so usage is checked first. A click anywhere else closes the panel and still does what it was for.
        if overUsage(point) { usageOpen.toggle(); return false }
        usageOpen = false
        // A question's button sits inside its chat's row, so it is checked first.
        if !isSearching, let hit = hitsInWindow.first(where: { $0.key.hasPrefix("answer:") && $0.value.contains(point) })?.key {
            let parts = hit.split(separator: ":", maxSplits: 2).map(String.init)
            if parts.count == 3, let index = Int(parts[1]), let chat = chats.first(where: { $0.id == parts[2] }),
               chat.buttons.indices.contains(index) {
                answer(chat, chat.buttons[index])
                return true
            }
        }
        if let id = rowsInWindow.first(where: { $0.value.contains(point) })?.key,
           let chat = chats.first(where: { $0.id == id }) {
            // Read before open(), which makes this chat the current one. Only a drawn family card reports a frame.
            if !isSearching, hitsInWindow["family:" + id] != nil,
               Family.titleClickToggles(folded: isFamilyFolded(id), parentInFront: id == currentId && claudeInFront) {
                toggleFamily(id)
            }
            endSearch()
            open(chat)
            return true
        }
        // The smallest frame wins: a card's right arrow sits inside the card. The arrow opens the project's page; a click
        // anywhere else on the card folds or opens it in place (Mo, 2026-11-14).
        guard !isSearching, let hit = hitsInWindow.filter({ $0.value.contains(point) })
                .min(by: { $0.value.width * $0.value.height < $1.value.width * $1.value.height })?.key else { return false }
        if hit.hasPrefix("rename:") { renameGroup(String(hit.dropFirst(7))) }
        else if hit.hasPrefix("open:") { openProject(String(hit.dropFirst(5))) }
        else if hit.hasPrefix("group:") { toggleExpanded(String(hit.dropFirst(6))) }
        else if hit.hasPrefix("family:") { toggleFamily(String(hit.dropFirst(7))) }
        else if hit.hasPrefix("section:") { toggleSection(String(hit.dropFirst(8))) }
        else if hit == "undo" { undo() }
        else if hit == "redo" { redo() }
        else if hit == "closed:toggle" { closedOpen.toggle() }
        else if hit == "quiet:show" { show(.chat) }
        else if hit.hasPrefix("view:"), let which = Showing(rawValue: String(hit.dropFirst(5))) { show(which) }
        else if hit.hasPrefix("reopen:"), let closedChat = closed.first(where: { $0.id == String(hit.dropFirst(7)) }) {
            reopen(closedChat)
            return true
        }
        else if hit.hasPrefix("home") { goHome() }
        return false
    }

    // MARK: Search (Cmd+F, or the magnifier in the header)

    @Published private(set) var isSearching = false
    // A new query starts back at the first match. The search box also writes its text back unchanged when Return
    // is pressed, which used to reset the selection and open the first match instead of the one picked.
    @Published var query = "" { didSet { if query != oldValue { selected = 0 } } }
    @Published var selected = 0
    // Set by the app: gives the board the keyboard while searching, and hands it back to Claude after.
    var onSearchChange: (Bool) -> Void = { _ in }

    // What the list draws: the whole board, or just the chats that match while searching.
    var shown: [Chat] {
        guard isSearching else { return chats }
        var said = transcripts.mapValues(\.said)
        // A regular chat has no transcript here: search reads Claude's summary of it instead.
        for chat in chats where chat.source == .chat && !chat.summary.isEmpty { said[chat.id] = ClaudeChats.said(chat) }
        return Search.filter(chats, query: query, said: said)
    }

    // Where a chat left off: the start of Claude's last reply, shown when a row is hovered. For a regular chat,
    // Claude's own summary of it.
    func leftOff(_ chat: Chat) -> String {
        if chat.source == .chat { return Transcript.excerpt(chat.summary) }
        return transcripts[chat.id].map { Transcript.excerpt($0.lastReply) } ?? ""
    }

    func startSearch() {
        guard !isSearching else { return }
        query = ""
        isSearching = true
        onSearchChange(true)
    }

    func endSearch() {
        guard isSearching else { return }
        isSearching = false
        query = ""
        onSearchChange(false)
    }

    // Closes the search without handing the keyboard to Claude, for when you have already moved to another app.
    var onSearchDropped: () -> Void = {}
    func dropSearch() {
        guard isSearching else { return }
        isSearching = false
        query = ""
        onSearchDropped()
    }

    func moveSelection(by step: Int) {
        let count = shown.count
        guard count > 0 else { return }
        selected = min(max(selected + step, 0), count - 1)
    }

    // While Cmd is held: the number each of the first nine chats on screen shows (see Shortcuts).
    @Published private(set) var shortcutNumbers: [String: Int] = [:]
    func showShortcuts(_ show: Bool) {
        let numbers = show ? Shortcuts.numbers(visibleChats) : [:]
        if numbers != shortcutNumbers { shortcutNumbers = numbers }
    }

    // Cmd+1 to Cmd+9: opens that chat. False when fewer chats are on screen, so the key goes on to Claude.
    func openShortcut(_ number: Int) -> Bool {
        guard let chat = Shortcuts.chat(number, in: visibleChats) else { return false }
        showShortcuts(false)
        endSearch()
        open(chat)
        return true
    }

    func openSelected() {
        let list = shown
        guard list.indices.contains(selected) else { return }
        let chat = list[selected]
        endSearch()
        open(chat)
    }

    // A purple or orange chat that has waited on the person past config.json's coldAfterMinutes.
    func waitedTooLong(_ chat: Chat) -> Bool {
        ChatBoardCore.waitedTooLong(chat, now: Date().timeIntervalSince1970 * 1000, limitMinutes: coldAfterMinutes)
    }

    // Opens a chat from the "Closed today" list in Claude, by the same link as any other chat.
    func reopen(_ closedChat: ClosedChat) {
        open(Chat(id: closedChat.id, localId: closedChat.id, title: closedChat.title, kind: .ready, line: "",
                  activeAt: 0, focusedAt: 0))
    }

    func isUnread(_ chat: Chat) -> Bool {
        Board.isUnread(chat, currentId: currentId, seenAt: seen[chat.id].map { $0.timeIntervalSince1970 * 1000 })
    }

    // Chats clicked here count as looked at right away, before the app's record catches up.
    @Published private var seen: [String: Date] = [:]

    func open(_ chat: Chat) {
        movedHere[chat.id] = nil
        seen[chat.id] = Date()
        clicked = (chat.id, Date())
        // A regular chat opens at Claude's own address for it; a Claude Code chat at its session's.
        let path = chat.source == .chat ? "chat" : "epitaxy"
        guard let url = URL(string: "claude://claude.ai/\(path)/\(chat.localId)") else { return }
        // CHAT_BOARD_OPEN_LOG=<file>: the end-to-end tests record the link instead of opening the real app.
        if let log = ProcessInfo.processInfo.environment["CHAT_BOARD_OPEN_LOG"] {
            let line = Data((url.absoluteString + "\n").utf8)
            if let handle = FileHandle(forWritingAtPath: log) {
                handle.seekToEndOfFile()
                handle.write(line)
                try? handle.close()
            } else {
                FileManager.default.createFile(atPath: log, contents: line)
            }
            return
        }
        NSWorkspace.shared.open(url)
    }

    // Presses a chat's own question button in Claude's window (see ClaudeAnswer.swift).
    private var answering: ClaudeAnswer?

    func answer(_ chat: Chat, _ button: AnswerButton) {
        if let reply = button.reply { return sendReply(chat, button, reply) }
        guard answering == nil else { notice.text = "Still answering the last one..."; return }
        notice.text = "Answering \(chat.title): \(button.label)..."
        // The press needs that chat open in Claude. Remember where Mo was so a good press puts him back there.
        let before = chats.first { $0.id == currentId && $0.id != chat.id }
        let front = NSWorkspace.shared.frontmostApplication
        let job = ClaudeAnswer(title: chat.title, button: button, openChat: { [weak self] in self?.open(chat) }) { [weak self] message in
            self?.notice.text = message
            self?.answering = nil
            // A failed press stays on that chat so the reason is in view.
            guard message.hasPrefix("Answered") else { return }
            self?.goBack(to: before, front: front)
        }
        answering = job
        job.start()
    }

    // Types an orange chat's go-ahead into it (see ClaudeReply.swift). Every check reads the files fresh, never the
    // board's last poll, because the board can be up to three seconds behind.
    private var replying: ClaudeReply?

    private func sendReply(_ chat: Chat, _ button: AnswerButton, _ reply: String) {
        guard replying == nil, answering == nil else { notice.text = "Still answering the last one..."; return }
        notice.text = "Sending \"\(reply)\" to \(chat.title)..."
        let before = chats.first { $0.id == currentId && $0.id != chat.id }
        let front = NSWorkspace.shared.frontmostApplication
        let rowPath = shareDir + "/rows/" + chat.id + ".json"
        let job = ClaudeReply(
            title: chat.title, reply: reply,
            openChat: { [weak self] in self?.open(chat) },
            isStillOffered: { stillOffered(button, row: json(rowPath)) },
            isOpen: { isFrontChat(chat.localId, records: freshRecords(), logTail: claudeLogTail()) },
            wasSent: { at in
                guard let row = json(rowPath) else { return false }
                return number(row["userAt"]) >= at - 2000
            }
        ) { [weak self] message in
            self?.notice.text = message
            self?.replying = nil
            guard message.hasPrefix("Sent") else { return }
            self?.goBack(to: before, front: front)
        }
        replying = job
        job.start()
    }

    private func goBack(to chat: Chat?, front: NSRunningApplication?) {
        if let chat { open(chat) }
        guard let front, front.bundleIdentifier != AppDelegate.claude,
              front.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        // Opening a chat link brings Claude forward, so hand the front back once that has happened.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { front.activate() }
    }

    // Archives through Claude's own window (see ClaudeArchive.swift). A plugin can't archive from a chat in auto mode.
    // The row goes at once. Claude's menus are worked one chat at a time, so more archives wait their turn.
    private var archiving: ClaudeArchive?
    private var archiveQueue: [Chat] = []

    func archive(_ chat: Chat) {
        guard optimistic.archives[chat.id] == nil else { return }
        optimistic.startArchive(chat, chats: everyChat, layout: layout)
        archiveQueue.append(chat)
        notice.text = "Archiving \(chat.title)..."
        reload(force: true)
        archiveNext()
    }

    private func archiveNext() {
        guard archiving == nil, !archiveQueue.isEmpty else { return }
        let asked = archiveQueue.removeFirst()
        // Claude may have archived or renamed it while it waited; its buttons go by the name it has now.
        guard let chat = everyChat.first(where: { $0.id == asked.id }) else {
            optimistic.failArchive(asked.id, layout: &layout)
            return archiveNext()
        }
        // A chat missing from Claude's sidebar (every regular chat, since Claude shows the Code list) is opened so
        // its header's menu can be used. Remember where Mo was so a good archive puts him back there, as answering does.
        let before = chats.first { $0.id == currentId && $0.id != chat.id }
        let front = NSWorkspace.shared.frontmostApplication
        var openedIt = false
        let job = ClaudeArchive(title: chat.title, openChat: { [weak self] in openedIt = true; self?.open(chat) }) { [weak self] message in
            guard let self else { return }
            self.archiving = nil
            if message.hasPrefix("Archived") {
                self.notice.text = message
                // The click is only a claim until the chat leaves Claude's list: settleSteps waits for that.
                self.optimistic.archiveAnswered(chat.id, at: Date().timeIntervalSince1970 * 1000)
                if openedIt { self.goBack(to: before, front: front) }
            } else {
                // A failed archive stays on that chat so the reason is in view, and its row comes back.
                self.putBackArchive(chat.id, saying: message)
                self.reload(force: true)
            }
            // After goBack has handed the front back, so the next one remembers the right app.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.archiveNext() }
        }
        archiving = job
        job.start()
    }

    // Both put-backs leave the redraw to the reload they run in, or that follows them.
    private func putBackArchive(_ id: String, saying message: String) {
        optimistic.failArchive(id, layout: &layout)
        showPutBack(id, message)
    }

    private func putBackDetach(_ localId: String, saying message: String) {
        optimistic.failDetach(localId, layout: &layout)
        guard let id = everyChat.first(where: { $0.localId == localId })?.id else { notice.text = message; return }
        pendingReveal[id] = nil
        movedHere[id] = nil
        showPutBack(id, message)
    }

    private func showPutBack(_ id: String, _ message: String) {
        saveLayout()
        notice.text = message
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.scrollTarget = id }
    }

    // Drops the steps Claude's list now shows as done, and puts back the ones that failed or never landed.
    private func settleSteps(now: Double) {
        readDetachAnswers(now: now)
        let late = optimistic.settle(everyChat, now: now)
        for id in late.archives {
            guard let title = optimistic.archives[id]?.title else { continue }
            putBackArchive(id, saying: "Claude didn't archive \(title). Try it from Claude's sidebar.")
        }
        for localId in late.detaches {
            guard let title = optimistic.detaches[localId]?.title else { continue }
            putBackDetach(localId, saying: "Claude didn't move \(title) to top level.")
        }
    }

    // The chat is drawn at its new spot at once (revealMoved shows where); settleSteps puts it back if Claude refuses.
    func detach(_ chat: Chat) {
        guard let parent = chat.parentLocalId, optimistic.detaches[chat.localId] == nil else { return }
        let dir = shareDir + "/requests"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        clearDetachFiles(chat.localId)
        // Session ids too: a chat's mod always knows its own, but only learns the app's id once it finds its record.
        let request = DetachRequest(localId: chat.localId, parentLocalId: parent, title: chat.title,
                                    sessionId: chat.id, parentSessionId: everyChat.first(where: { $0.localId == parent })?.id)
        guard let data = request.data(), FileManager.default.createFile(atPath: "\(dir)/\(request.fileName)", contents: data) else {
            notice.text = "Couldn't move \(chat.title): the request file couldn't be written."
            return
        }
        optimistic.startDetach(chat, layout: layout)
        pendingReveal[chat.id] = Date().timeIntervalSince1970 * 1000 + 30000
        reload(force: true)
    }

    private func clearDetachFiles(_ localId: String) {
        for name in DetachRequest.fileNames(localId) { try? FileManager.default.removeItem(atPath: "\(shareDir)/requests/\(name)") }
    }

    // Only the side chat itself or the chat that started it can do this, so one of them has to be open.
    private func readDetachAnswers(now: Double) {
        for (localId, step) in optimistic.detaches where step.answeredAt == nil {
            if let result = json("\(shareDir)/requests/\(DetachRequest.resultFileName(localId))") {
                clearDetachFiles(localId)
                if let text = result["text"] as? String, text.hasPrefix("Couldn't") {
                    putBackDetach(localId, saying: text)
                } else {
                    optimistic.detachAnswered(localId, at: now)
                }
            } else if let request = json("\(shareDir)/requests/detach-\(localId).json"), now - number(request["at"]) > 20000 {
                clearDetachFiles(localId)
                putBackDetach(localId, saying: "Couldn't move \(step.title): open it, or the chat that started it, and try again.")
            }
        }
    }

    // Shows each detached chat once it is drawn at its new spot, out from under its parent: unfolds the section and
    // card around it, leaves a project page it isn't on, scrolls to it, names the place, and tags the row.
    private func revealMoved() {
        let now = Date().timeIntervalSince1970 * 1000
        for (id, until) in pendingReveal {
            guard let chat = chats.first(where: { $0.id == id }),
                  let place = Tree.place(of: id, in: tree), !place.isChild else {
                if now > until { pendingReveal[id] = nil }
                continue
            }
            pendingReveal[id] = nil
            if let open = openGroupId, open != place.cardId, open != place.parentCardId { goHome() }
            if let section = place.sectionId, layout.sections[section]?.collapsed == true { toggleSection(section) }
            if let card = place.parentCardId, !isExpanded(card) { toggleExpanded(card) }
            if let card = place.cardId, !isExpanded(card) { toggleExpanded(card) }
            movedHere[id] = now
            notice.text = "Moved \(chat.title) \(place.phrase)."
            // After the unfold has been drawn, so the row is there to scroll to.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.scrollTarget = id }
        }
    }

    // `--moved <words>` in a snapshot: tags the chat whose title holds these words as just moved.
    func previewMoved(_ words: String) {
        if let chat = chats.first(where: { $0.title.localizedCaseInsensitiveContains(words) }) {
            movedHere[chat.id] = Date().timeIntervalSince1970 * 1000
        }
    }

    // MARK: Rename a chat in place

    // What is being renamed on the board (a chat's id, or "group:<id>" for a card), and the text in its field.
    @Published private(set) var editingId: String?
    @Published var editText = ""
    // Set by the app: gives the board the keyboard while a title is edited, and hands it back to Claude after.
    var onEditChange: (Bool) -> Void = { _ in }

    // Right-click > Rename chat turns the row's title into a text field holding the FULL title (a card's row shows
    // only the task, and saving that would drop the [tag] project part). Return saves, Esc or an unchanged name cancels.
    func startRename(_ chat: Chat) {
        guard pendingRename[chat.localId] == nil else { notice.text = "Still renaming \(chat.title)..."; return }
        endSearch()
        editText = chat.title
        editingId = chat.id
        onEditChange(true)
    }

    func commitRename() {
        guard let id = editingId else { return }
        let typed = editText
        finishEditing(handBack: true)
        submitEdit(id, typed: typed)
    }

    func cancelRename() {
        guard editingId != nil else { return }
        finishEditing(handBack: true)
    }

    // The board lost the keyboard (you clicked into Claude or another app): what you typed is kept, like Finder,
    // but the keyboard stays where you clicked.
    func dropRename() {
        guard let id = editingId else { return }
        let typed = editText
        finishEditing(handBack: false)
        submitEdit(id, typed: typed)
    }

    private func finishEditing(handBack: Bool) {
        editingId = nil
        editText = ""
        if handBack { onEditChange(false) }
    }

    // The name the board shows for a chat while Claude hasn't caught up with a rename yet.
    func pendingName(_ chat: Chat) -> String? {
        guard let pending = pendingRename[chat.localId], chat.title != pending.name else { return nil }
        return pending.name
    }

    // Any open chat's mod carries out the rename through Claude's own rename tool.
    func submitRename(_ chat: Chat, typed: String) {
        guard pendingRename[chat.localId] == nil else { notice.text = "Still renaming \(chat.title)..."; return }
        guard let name = RenameRequest.cleanName(typed, current: chat.title) else {
            if typed.trimmingCharacters(in: .whitespacesAndNewlines).count > 200 {
                notice.text = "That name is too long: Claude allows 200 characters."
            }
            return
        }
        // A name typed in Claude's own sidebar can only be replaced there.
        if chat.nameIsPersons { return renameInClaude(chat, to: name) }
        let dir = shareDir + "/requests"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        for leftover in RenameRequest.fileNames(chat.localId) { try? FileManager.default.removeItem(atPath: "\(dir)/\(leftover)") }
        let request = RenameRequest(localId: chat.localId, title: chat.title, name: name)
        guard let data = request.data(), FileManager.default.createFile(atPath: "\(dir)/\(request.fileName)", contents: data) else {
            notice.text = "Couldn't rename \(chat.title): the request file couldn't be written."
            return
        }
        pendingRename[chat.localId] = (chat.title, name, nil)
        objectWillChange.send()
        notice.text = "Renaming to \(name)..."
    }

    // Claude's own Rename, through its window (see ClaudeRename.swift). The sidebar may flash open for a moment.
    private var renamingInClaude: ClaudeRename?

    private func renameInClaude(_ chat: Chat, to name: String) {
        guard renamingInClaude == nil else { notice.text = "Still renaming the last one..."; return }
        pendingRename[chat.localId] = (chat.title, name, nil)
        objectWillChange.send()
        notice.text = "Renaming to \(name) in Claude..."
        let job = ClaudeRename(title: chat.title, name: name, openChat: { [weak self] in self?.open(chat) }) { [weak self] message in
            guard let self else { return }
            self.renamingInClaude = nil
            self.notice.text = message
            // Pressing Return is only a claim: settleRenames waits for Claude's list to show the new name.
            let now = Date().timeIntervalSince1970 * 1000
            self.pendingRename[chat.localId] = message.hasPrefix("Couldn't") ? nil : (chat.title, name, now)
            self.objectWillChange.send()
        }
        renamingInClaude = job
        job.start()
    }

    // The chat's answer is only a claim until Claude's own list shows the new title, so the board waits for that too.
    private func settleRenames() {
        let now = Date().timeIntervalSince1970 * 1000
        for (localId, pending) in pendingRename {
            let clear = { for name in RenameRequest.fileNames(localId) { try? FileManager.default.removeItem(atPath: "\(shareDir)/requests/\(name)") } }
            let shown = chats.first(where: { $0.localId == localId })?.title
            if let answeredAt = pending.answeredAt {
                if shown == pending.name {
                    pendingRename[localId] = nil
                    objectWillChange.send()
                } else if now - answeredAt > 15000 {
                    notice.text = "Claude still shows the old name for \(pending.title)."
                    pendingRename[localId] = nil
                    objectWillChange.send()
                }
            } else if let result = json("\(shareDir)/requests/\(RenameRequest.resultFileName(localId))") {
                let text = result["text"] as? String ?? "Renamed \(pending.title)."
                clear()
                // The list said Claude named it, but the person had renamed it in Claude since: use Claude's menu.
                if text.contains("set by the user"), let chat = chats.first(where: { $0.localId == localId }) {
                    pendingRename[localId] = nil
                    renameInClaude(chat, to: pending.name)
                    continue
                }
                notice.text = text
                pendingRename[localId] = text.hasPrefix("Couldn't") ? nil : (pending.title, pending.name, now)
                objectWillChange.send()
            } else if let request = json("\(shareDir)/requests/rename-\(localId).json"),
                      now - number(request["at"]) > 20000 {
                notice.text = "Couldn't rename \(pending.title): no open chat picked it up. Run /reload-plugins in any chat and try again."
                pendingRename[localId] = nil
                objectWillChange.send()
                clear()
            }
        }
    }
}

// Finds the chats started from the phone (see ChatBoardCore/PhoneChats.swift). Their transcripts are read only from
// where the last read stopped, and only rows active in the last 3 days without a record are looked up.
struct PhoneChatReader {
    private let projectsDir = home + "/.claude/projects"
    private var paths: [String: (path: String?, checkedAt: Double)] = [:]   // by CLI session id
    private var reads: [String: (offset: UInt64, partial: Data, seen: PhoneChats.Seen)] = [:]   // by path
    private var live: Set<String> = []
    private var liveAt: Double = 0

    mutating func records(rows: [String: [String: Any]], recorded: Set<String>) -> [[String: Any]] {
        let now = Date().timeIntervalSince1970 * 1000
        let candidates = rows.filter { id, row in
            !recorded.contains(id) && row["isOff"] as? Bool != true
                && now - max(number(row["userAt"]), number(row["repliedAt"])) < 3 * 86_400_000
        }
        guard !candidates.isEmpty else { return [] }
        if now - liveAt > 5000 { live = PhoneChats.liveSessions(ps: runPs()); liveAt = now }
        guard !live.isEmpty else { return [] }
        var out: [[String: Any]] = []
        for id in candidates.keys {
            guard let path = transcript(id, now: now) else { continue }
            let seen = read(path)
            if let record = PhoneChats.record(cliSessionId: id, seen: seen, live: live, lastActivityAt: mtimeMs(path),
                                              server: rows[id]?["server"] as? [String: Any]) {
                out.append(record)
            }
        }
        return out
    }

    private mutating func transcript(_ id: String, now: Double) -> String? {
        if let known = paths[id], known.path != nil || now - known.checkedAt < 60_000 { return known.path }
        let dirs = (try? FileManager.default.contentsOfDirectory(atPath: projectsDir)) ?? []
        let root = projectsDir
        let path = dirs.lazy.map { "\(root)/\($0)/\(id).jsonl" }.first { FileManager.default.fileExists(atPath: $0) }
        paths[id] = (path, now)
        return path
    }

    private mutating func read(_ path: String) -> PhoneChats.Seen {
        var state = reads[path] ?? (0, Data(), PhoneChats.Seen())
        guard let handle = FileHandle(forReadingAtPath: path) else { return state.seen }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        if size < state.offset { state = (0, Data(), PhoneChats.Seen()) }   // rewritten: start over
        guard size > state.offset else { return state.seen }
        try? handle.seek(toOffset: state.offset)
        var data = state.partial + ((try? handle.readToEnd()) ?? Data())
        state.offset = size
        // Keep a line that's still being written for the next read.
        if let lastNewline = data.lastIndex(of: 0x0A) {
            state.partial = data[(lastNewline + 1)...]
            data = data[..<lastNewline]
        } else {
            state.partial = data
            data = Data()
        }
        let text = String(decoding: data, as: UTF8.self)
        PhoneChats.read(lines: text.split(separator: "\n"), into: &state.seen)
        reads[path] = state
        return state.seen
    }

    private func runPs() -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-axo", "command"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    private func mtimeMs(_ path: String) -> Double {
        let attributes = try? FileManager.default.attributesOfItem(atPath: path)
        return ((attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0) * 1000
    }
}


// Reads Claude's cache of the regular chat list in the background (see ChatBoardCore/ClaudeChatCache.swift), and
// again only after its files change, at most every five seconds. Answers with the chats, or nil when the cache
// can't be read; it says nothing when there was nothing new to read.
final class ClaudeChatReader: @unchecked Sendable {
    private let demoFile = demoRoot.map { $0 + "/claude-chats.json" }
    private let queue = DispatchQueue(label: "chat-board.claude-chats", qos: .utility)
    // Touched only on `queue`.
    private var signature: String?
    private var lastRead = Date.distantPast

    func refresh(done: @escaping @MainActor ([Chat]?) -> Void) {
        queue.async { [self] in
            let now = Date()
            let current = stamp()
            guard current != signature, signature == nil || now.timeIntervalSince(lastRead) >= 5 else { return }
            lastRead = now
            let chats = read()
            // A failed read is tried again on the next pass: the app may have been mid-write.
            signature = chats == nil ? "" : current
            DispatchQueue.main.async { MainActor.assumeIsolated { done(chats) } }
        }
    }

    // The cache's files with their sizes and dates: when none changed, neither did the list.
    private func stamp() -> String {
        if let demoFile { return "\(mtime(demoFile))" }
        let manager = FileManager.default
        let names = ((try? manager.contentsOfDirectory(atPath: claudeCacheDir)) ?? []).sorted()
        return names.map { name -> String in
            let attributes = try? manager.attributesOfItem(atPath: claudeCacheDir + "/" + name)
            let size = (attributes?[.size] as? NSNumber)?.intValue ?? 0
            let date = (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            return "\(name):\(size):\(date)"
        }.joined(separator: "|")
    }

    private func read() -> [Chat]? {
        if let demoFile {
            // A demo with no file has no regular chats.
            guard let data = FileManager.default.contents(atPath: demoFile) else { return [] }
            return ((try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]]).map(ClaudeChats.chats(rows:))
        }
        // Someone who has never opened Claude's Chat tab has no cache: that is no regular chats, not an error.
        guard FileManager.default.fileExists(atPath: claudeCacheDir) else { return [] }
        return ClaudeChatCache.chatRows(inFolder: claudeCacheDir).map(ClaudeChats.chats(rows:))
    }
}

// Reads the open chats' transcripts in the background for search and the hover (see ChatBoardCore/Transcript.swift).
// The first pass reads each file once; after that only lines added since. Only chats the board lists are read, so a
// private folder's transcripts are never opened.
final class TranscriptIndex: @unchecked Sendable {
    private let projectsDir = demoRoot.map { $0 + "/projects" } ?? home + "/.claude/projects"
    private let queue = DispatchQueue(label: "chat-board.transcripts", qos: .utility)
    // Touched only on `queue`.
    private var reads: [String: (offset: UInt64, partial: Data, text: TranscriptText)] = [:]   // by path
    private var paths: [String: String] = [:]   // by CLI session id
    private var busy = false

    func refresh(ids: [String], done: @escaping @MainActor ([String: TranscriptText]) -> Void) {
        queue.async { [self] in
            guard !busy else { return }
            busy = true
            defer { busy = false }
            let missing = ids.filter { paths[$0] == nil }
            if !missing.isEmpty {
                let dirs = (try? FileManager.default.contentsOfDirectory(atPath: projectsDir)) ?? []
                for id in missing {
                    if let path = dirs.lazy.map({ "\(self.projectsDir)/\($0)/\(id).jsonl" })
                        .first(where: { FileManager.default.fileExists(atPath: $0) }) { paths[id] = path }
                }
            }
            var out: [String: TranscriptText] = [:]
            for id in ids { if let path = paths[id] { out[id] = read(path) } }
            DispatchQueue.main.async { MainActor.assumeIsolated { done(out) } }
        }
    }

    private func read(_ path: String) -> TranscriptText {
        var state = reads[path] ?? (0, Data(), TranscriptText())
        guard let handle = FileHandle(forReadingAtPath: path) else { return state.text }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        if size < state.offset { state = (0, Data(), TranscriptText()) }   // rewritten: start over
        guard size > state.offset else { return state.text }
        try? handle.seek(toOffset: state.offset)
        // 4 MB at a time: a first read of a long chat is tens of MB, and holding it all at once spiked memory.
        while state.offset < size, let chunk = try? handle.read(upToCount: 4 << 20), !chunk.isEmpty {
            state.offset += UInt64(chunk.count)
            var data = state.partial + chunk
            // Keep a line that's still being written for the next chunk or read. Copied out: a slice would keep the
            // whole 4 MB chunk alive for as long as the board runs.
            if let lastNewline = data.lastIndex(of: 0x0A) {
                state.partial = Data(data[(lastNewline + 1)...])
                data = data[..<lastNewline]
            } else {
                state.partial = data
                continue
            }
            autoreleasepool {
                Transcript.read(lines: String(decoding: data, as: UTF8.self).split(separator: "\n"), into: &state.text)
            }
        }
        reads[path] = state
        return state.text
    }
}
