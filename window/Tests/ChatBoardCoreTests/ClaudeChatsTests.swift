import Foundation
import Testing
@testable import ChatBoardCore

// Regular Claude chats on the board (Mo, 2026-12-12). Every chat, name and project here is made up.

// MARK: Builders: the same byte formats the Claude app writes, made by hand

private func varint(_ value: Int) -> [UInt8] {
    var out: [UInt8] = []
    var left = value
    repeat {
        out.append(UInt8(left & 0x7f) | (left > 0x7f ? 0x80 : 0))
        left >>= 7
    } while left > 0
    return out
}

private func little(_ value: UInt64, _ count: Int) -> [UInt8] {
    (0..<count).map { UInt8((value >> (8 * UInt64($0))) & 0xff) }
}

// Snappy with literals only: valid, just not small.
private func snappy(_ bytes: [UInt8]) -> [UInt8] {
    var out = varint(bytes.count)
    var at = 0
    while at < bytes.count {
        let count = min(60, bytes.count - at)
        out.append(UInt8((count - 1) << 2))
        out += bytes[at..<(at + count)]
        at += count
    }
    return out
}

// A JavaScript value the way V8 saves it.
private indirect enum JS {
    case object([(String, JS)]), list([JS]), text(String), wide(String), int(Int), double(Double), bool(Bool), null

    var bytes: [UInt8] {
        switch self {
        case .object(let pairs):
            return [UInt8(ascii: "o")] + pairs.flatMap { JS.text($0.0).bytes + $0.1.bytes } + [UInt8(ascii: "{")] + varint(pairs.count)
        case .list(let items):
            return [UInt8(ascii: "A")] + varint(items.count) + items.flatMap(\.bytes) + [UInt8(ascii: "$")] + varint(0) + varint(items.count)
        case .text(let text):
            return [UInt8(ascii: "\"")] + varint(text.utf8.count) + Array(text.utf8)
        case .wide(let text):
            let units = Array(text.utf16)
            return [UInt8(ascii: "c")] + varint(units.count * 2) + units.flatMap { [UInt8($0 & 0xff), UInt8($0 >> 8)] }
        case .int(let value):
            return [UInt8(ascii: "I")] + varint(value >= 0 ? value << 1 : (-value << 1) - 1)
        case .double(let value):
            return [UInt8(ascii: "N")] + little(value.bitPattern, 8)
        case .bool(let value):
            return [UInt8(ascii: value ? "T" : "F")]
        case .null:
            return [UInt8(ascii: "0")]
        }
    }

    // With the page's wrapper and V8's own header in front, as the app stores it.
    var saved: [UInt8] { [0xff, 0x15, 0xfe] + [UInt8](repeating: 0, count: 12) + [0xff, 0x0f] + bytes }
}

private func row(_ id: String, _ name: String, updated: String, read: String? = nil, settled: String? = nil,
                 starred: Bool = false, project: String? = nil, platform: String = "CLAUDE_AI", summary: String = "",
                 archived: Bool = false, temporary: Bool = false) -> [String: Any] {
    var row: [String: Any] = ["uuid": id, "name": name, "updated_at": updated, "is_starred": starred,
                              "platform": platform, "summary": summary, "is_archived": archived, "is_temporary": temporary]
    if let read { row["last_read_at"] = read }
    if let settled { row["last_settled_at"] = settled }
    if let project { row["project"] = ["name": project, "uuid": "p-" + project] }
    return row
}

private func jsRow(_ id: String, _ name: String, updated: String) -> JS {
    .object([("uuid", .text(id)), ("name", .wide(name)), ("updated_at", .text(updated)), ("is_starred", .bool(false)),
             ("project", .null), ("turns", .int(3)), ("score", .double(0.5))])
}

// The saved cache: one query with the chat list in pages, one unrelated query.
private func cache(_ rows: [JS]) -> JS {
    .object([
        ("timestamp", .double(1_800_000_000_000)),
        ("clientState", .object([("queries", .list([
            .object([("queryKey", .list([.text("current_account")])), ("state", .object([("data", .object([("name", .text("someone"))]))]))]),
            .object([("queryKey", .list([.text("chat_conversation_list"), .object([("orgUuid", .text("org"))]), .text("infinite")])),
                     ("state", .object([("data", .object([("pages", .list([.object([("has_more", .bool(true)), ("data", .list(rows))])]))]))]))]),
        ]))])),
    ])
}

// A key of the app's database: database 5, store 1, then which index and the entry's name.
private func key(_ name: String, index: UInt8 = 1) -> [UInt8] {
    [0, 5, 1, index] + ClaudeChatCache.textKey(name)
}

// One write as a table or log holds it: the key, then when it was written and whether it is a value or a delete.
private func tableFile(_ writes: [(key: [UInt8], sequence: UInt64, value: [UInt8]?)], compressed: Bool) -> [UInt8] {
    var block: [UInt8] = []
    for write in writes {
        let internalKey = write.key + little(write.sequence << 8 | (write.value == nil ? 0 : 1), 8)
        block += varint(0) + varint(internalKey.count) + varint(write.value?.count ?? 0) + internalKey + (write.value ?? [])
    }
    block += little(0, 4) + little(1, 4)
    let body = compressed ? snappy(block) : block
    var file = body + [compressed ? 1 : 0] + little(0, 4)
    let indexKey = writes.last!.key + little(0, 8)
    var index = varint(0) + varint(indexKey.count)
    let handle = varint(0) + varint(body.count)
    index += varint(handle.count) + indexKey + handle + little(0, 4) + little(1, 4)
    let indexOffset = file.count
    file += index + [0] + little(0, 4)
    var footer = varint(0) + varint(0) + varint(indexOffset) + varint(index.count)
    footer += [UInt8](repeating: 0, count: 40 - footer.count)
    return file + footer + ClaudeChatCache.tableMagic
}

// A log file holding one batch of writes, cut into the 32 KB blocks LevelDB uses.
private func logFile(_ writes: [(key: [UInt8], value: [UInt8]?)], sequence: UInt64) -> [UInt8] {
    var batch = little(sequence, 8) + little(UInt64(writes.count), 4)
    for write in writes {
        batch += [write.value == nil ? 0 : 1] + varint(write.key.count) + write.key
        if let value = write.value { batch += varint(value.count) + value }
    }
    var file: [UInt8] = []
    var at = 0
    var isFirst = true
    while at < batch.count {
        let room = 32768 - file.count % 32768 - 7
        let count = min(room, batch.count - at)
        let isLast = at + count == batch.count
        let kind: UInt8 = isFirst && isLast ? 1 : isFirst ? 2 : isLast ? 4 : 3
        file += little(0, 4) + little(UInt64(count), 2) + [kind] + batch[at..<(at + count)]
        at += count
        isFirst = false
    }
    return file
}

private func folder() -> String {
    let path = NSTemporaryDirectory() + "chat-board-test-" + UUID().uuidString + "/store.indexeddb.leveldb"
    try! FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
    return path
}

private func write(_ bytes: [UInt8], _ path: String) {
    try! FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    FileManager.default.createFile(atPath: path, contents: Data(bytes))
}

// A value as the store holds it: a version number, then the Snappy-compressed object.
private func stored(_ value: JS) -> [UInt8] {
    varint(40000) + [0xff, 0x11, 0x02] + snappy(value.saved)
}

private func names(_ rows: [[String: Any]]) -> [String] { rows.compactMap { $0["name"] as? String } }

private let hour: Double = 60 * 60000
private let now = ClaudeChats.time("2026-06-10T12:00:00Z")

@Suite struct ClaudeChatCacheTests {
    @Test func snappyRepeatsARunByCopyingOverItself() throws {
        // "ab", then copy six bytes from two back: the copy reads bytes it has just written.
        let packed: [UInt8] = [8, 0x04, 0x61, 0x62, 0x09, 0x02]
        #expect(try ClaudeChatCache.unsnappy(packed) == Array("abababab".utf8))
        // The same bytes claiming to unpack to nine: refused, not padded.
        #expect(throws: ClaudeChatCache.Unreadable.self) { try ClaudeChatCache.unsnappy([9, 0x04, 0x61, 0x62, 0x09, 0x02]) }
        // A copy from before the start.
        #expect(throws: ClaudeChatCache.Unreadable.self) { try ClaudeChatCache.unsnappy([8, 0x04, 0x61, 0x62, 0x09, 0x07]) }
    }

    @Test func readsASavedJavaScriptObject() throws {
        let value = JS.object([("name", .wide("Café plans ✓")), ("plain", .text("abc")), ("count", .int(-7)),
                               ("ratio", .double(2.5)), ("on", .bool(true)), ("none", .null),
                               ("list", .list([.int(1), .text("two"), .object([("deep", .bool(false))])]))])
        let read = try ClaudeChatCache.decode(value.saved) as? [String: Any]
        #expect(read?["name"] as? String == "Café plans ✓")
        #expect(read?["plain"] as? String == "abc")
        #expect(read?["count"] as? Double == -7)
        #expect(read?["ratio"] as? Double == 2.5)
        #expect(read?["on"] as? Bool == true)
        #expect(read?["none"] is NSNull)
        let list = read?["list"] as? [Any]
        #expect(list?.count == 3)
        #expect((list?[2] as? [String: Any])?["deep"] as? Bool == false)
    }

    @Test func aValueItDoesNotKnowIsRefusedNotGuessed() {
        // A tag this reader has no rule for, where a value should start.
        #expect(throws: ClaudeChatCache.Unreadable.self) { try ClaudeChatCache.decode([0xff, 0x0f, UInt8(ascii: "o"), UInt8(ascii: "\""), 1, 0x61, UInt8(ascii: "Z")]) }
        // An object cut off before its end.
        let whole = JS.object([("name", .text("abc"))]).saved
        #expect(throws: ClaudeChatCache.Unreadable.self) { try ClaudeChatCache.decode(Array(whole.dropLast(4))) }
    }

    @Test func findsTheChatListInTheAppsDatabase() throws {
        let dir = folder()
        let value = stored(cache([jsRow("u1", "Plan the garden beds", updated: "2026-06-10T10:00:00.000000Z"),
                                  jsRow("u2", "Compare two kettles", updated: "2026-06-09T10:00:00.000000Z")]))
        write(tableFile([(key("react-query-cache"), 7, value), (key("react-query-cache", index: 2), 7, [1, 2])], compressed: true),
              dir + "/000005.ldb")
        let rows = try #require(ClaudeChatCache.chatRows(inFolder: dir))
        #expect(names(rows) == ["Plan the garden beds", "Compare two kettles"])
        #expect(ClaudeChats.chats(rows: rows).map(\.id) == ["chat:u1", "chat:u2"])
    }

    @Test func theNewestWriteWinsAndADeleteHidesTheEntry() throws {
        let dir = folder()
        let old = stored(cache([jsRow("u1", "An old name", updated: "2026-06-01T10:00:00Z")]))
        // Big enough to span two of the log's 32 KB blocks.
        let many = (0..<400).map { jsRow("u\($0)", "Chat number \($0) about nothing in particular at all", updated: "2026-06-10T10:00:00Z") }
        let new = stored(cache(many))
        #expect(new.count > 40000)
        write(tableFile([(key("react-query-cache"), 7, old)], compressed: false), dir + "/000005.ldb")
        #expect(names(ClaudeChatCache.chatRows(inFolder: dir) ?? []) == ["An old name"])
        write(logFile([(key("react-query-cache"), new)], sequence: 9), dir + "/000006.log")
        #expect(ClaudeChatCache.chatRows(inFolder: dir)?.count == 400)
        // A log cut off mid-record (the app is writing it): the record is skipped, the older value still reads.
        let dir2 = folder()
        write(tableFile([(key("react-query-cache"), 7, old)], compressed: false), dir2 + "/000005.ldb")
        write(Array(logFile([(key("react-query-cache"), new)], sequence: 9).dropLast(500)), dir2 + "/000006.log")
        #expect(names(ClaudeChatCache.chatRows(inFolder: dir2) ?? []) == ["An old name"])
        // A delete newer than both: the entry is gone, so there is no list (not the stale one).
        write(logFile([(key("react-query-cache"), nil)], sequence: 12), dir + "/000007.log")
        #expect(ClaudeChatCache.chatRows(inFolder: dir) == nil || ClaudeChatCache.chatRows(inFolder: dir)?.isEmpty == true)
        #expect(try ClaudeChatCache.object(inFolder: dir) == nil)
    }

    @Test func aValueKeptInAFileIsReadFromThatFile() throws {
        let dir = folder()
        let object = cache([jsRow("u1", "Kept in a file", updated: "2026-06-10T10:00:00Z")])
        // The store holds a note ("in file 0 of this entry"), and index 3 says that file's number: 0x9a71.
        let note = varint(40000) + [0xff, 0x11, 0x01] + varint(123456) + varint(0)
        let type = Array("application/x".utf16)
        let pointer = [UInt8(0)] + varint(0x9a71) + varint(type.count) + type.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xff)] } + varint(123456)
        write(tableFile([(key("react-query-cache"), 7, note), (key("react-query-cache", index: 3), 7, pointer)], compressed: true),
              dir + "/000005.ldb")
        // Without the file there is no list.
        #expect(ClaudeChatCache.chatRows(inFolder: dir) == nil)
        let blobs = (dir as NSString).deletingPathExtension + ".blob"
        write([0xff, 0x11, 0x02] + snappy(object.saved), blobs + "/5/9a/9a71")
        #expect(names(ClaudeChatCache.chatRows(inFolder: dir) ?? []) == ["Kept in a file"])
    }

    @Test func aBrokenTableMeansNoListRatherThanAnOldOne() {
        let dir = folder()
        let value = stored(cache([jsRow("u1", "Fine", updated: "2026-06-10T10:00:00Z")]))
        write(tableFile([(key("react-query-cache"), 7, value)], compressed: true), dir + "/000005.ldb")
        #expect(ClaudeChatCache.chatRows(inFolder: dir)?.count == 1)
        // A second table that isn't one (it could hold a newer value).
        write(Array("not a table at all, just some bytes that are long enough to look at".utf8), dir + "/000006.ldb")
        #expect(ClaudeChatCache.chatRows(inFolder: dir) == nil)
        // No database folder at all.
        #expect(ClaudeChatCache.chatRows(inFolder: dir + "-missing") == nil)
    }

    @Test func eachChatIsListedOnceWithItsNewestCopy() {
        let starredList: [String: Any] = ["queryKey": ["chat_conversation_list", ["starred": true]],
                                          "state": ["data": ["data": [row("a", "Renamed since", updated: "2026-06-10T11:00:00Z", starred: true)]]]]
        let pages: [String: Any] = ["queryKey": ["chat_conversation_list", "infinite"],
                                    "state": ["data": ["pages": [["data": [row("a", "Old name", updated: "2026-06-10T09:00:00Z"),
                                                                          row("b", "Another", updated: "2026-06-09T09:00:00Z")]]]]]]
        let other: [String: Any] = ["queryKey": ["project_list"], "state": ["data": [["name": "not a chat", "uuid": "p"]]]]
        let rows = ClaudeChatCache.rows(in: ["clientState": ["queries": [pages, other, starredList]]])
        #expect(names(rows) == ["Renamed since", "Another"])
        #expect(ClaudeChatCache.rows(in: ["clientState": ["queries": [other]]]).isEmpty)
        #expect(ClaudeChatCache.rows(in: nil).isEmpty)
    }
}

@Suite struct ClaudeChatsTests {
    @Test func readsClaudesTimestamps() {
        let format = ISO8601DateFormatter()
        let whole = format.date(from: "2026-12-12T19:34:11Z")!.timeIntervalSince1970 * 1000
        #expect(ClaudeChats.time("2026-12-12T19:34:11.500000Z") == whole + 500)
        #expect(ClaudeChats.time("2026-12-12T19:34:11+00:00") == whole)
        #expect(ClaudeChats.time("2024-02-29T00:00:00Z") == format.date(from: "2024-02-29T00:00:00Z")!.timeIntervalSince1970 * 1000)
        #expect(ClaudeChats.time("1999-01-01T00:00:00Z") == format.date(from: "1999-01-01T00:00:00Z")!.timeIntervalSince1970 * 1000)
        // Not a time, another zone, nothing: all read as "no time", never as a guess.
        #expect(ClaudeChats.time("yesterday at about noon") == 0)
        #expect(ClaudeChats.time("2026-12-12T19:34:11-08:00") == 0)
        #expect(ClaudeChats.time(nil) == 0)
        #expect(ClaudeChats.time(12) == 0)
    }

    @Test func aReplyNotOpenedIsANewReplyAndOneWatchedArrivingIsNot() throws {
        // The reply ended 40 minutes after the last read.
        let fresh = try #require(ClaudeChats.chat(row: row("a", "Garden beds", updated: "2026-06-10T10:40:00Z",
                                                           read: "2026-06-10T10:00:00Z", settled: "2026-06-10T10:40:00Z")))
        #expect(fresh.kind == .yourMove)
        #expect(fresh.line == ClaudeChats.newReplyLine)
        #expect(Board.isUnread(fresh, currentId: nil, seenAt: nil))
        #expect(fresh.waitingSince == fresh.finishedAt)
        #expect(fresh.source == .chat)
        #expect(fresh.localId == "a")
        // The reply ended 81 seconds after the read stamp: the person was watching it arrive.
        let watched = try #require(ClaudeChats.chat(row: row("b", "Kettles", updated: "2026-06-10T10:01:21Z",
                                                             read: "2026-06-10T10:00:00Z", settled: "2026-06-10T10:01:21Z")))
        #expect(watched.kind == .quiet)
        #expect(watched.line.isEmpty)
        #expect(!Board.isUnread(watched, currentId: nil, seenAt: nil))
        #expect(watched.waitingSince == 0)
        // Read after the reply.
        let read = try #require(ClaudeChats.chat(row: row("c", "Soup", updated: "2026-06-10T10:00:00Z",
                                                          read: "2026-06-10T11:00:00Z", settled: "2026-06-10T10:00:00Z")))
        #expect(read.kind == .quiet)
        // A voice chat with neither stamp.
        let voice = try #require(ClaudeChats.chat(row: row("d", "Walk and talk", updated: "2026-06-10T10:00:00Z", platform: "VOICE")))
        #expect(voice.kind == .quiet)
        #expect(voice.isVoice)
        #expect(!fresh.isVoice)
        // Never read at all, but replied to.
        let unread = try #require(ClaudeChats.chat(row: row("e", "Never opened", updated: "2026-06-10T10:00:00Z", settled: "2026-06-10T10:00:00Z")))
        #expect(unread.kind == .yourMove)
    }

    @Test func keepsWhatOnlyARegularChatHas() throws {
        let made = try #require(ClaudeChats.chat(row: row("a", "  ", updated: "2026-06-10T10:00:00Z", starred: true,
                                                          project: "Recipes", summary: " A long talk about soup. ")))
        #expect(made.title == "Untitled chat")
        #expect(made.isStarred)
        #expect(made.claudeProject == "Recipes")
        #expect(made.summary == "A long talk about soup.")
        #expect(made.nameIsPersons)
        #expect(ClaudeChats.said(made).contains(" soup "))
        #expect(ClaudeChats.chat(row: row("b", "Gone", updated: "2026-06-10T10:00:00Z", archived: true)) == nil)
        #expect(ClaudeChats.chat(row: row("c", "Incognito", updated: "2026-06-10T10:00:00Z", temporary: true)) == nil)
        #expect(ClaudeChats.chat(row: ["name": "no id"]) == nil)
    }

    private func regular(_ id: String, updatedHoursAgo: Double, newReply: Bool = false, project: String? = nil,
                         name: String? = nil) -> Chat {
        let at = Date(timeIntervalSince1970: (now - updatedHoursAgo * hour) / 1000)
        let stamp = ISO8601DateFormatter().string(from: at)
        let before = ISO8601DateFormatter().string(from: at.addingTimeInterval(-3600))
        return ClaudeChats.chat(row: row(id, name ?? "Chat \(id)", updated: stamp, read: newReply ? before : stamp, settled: stamp,
                                         project: project))!
    }

    private func code(_ id: String, _ title: String = "plain", kind: Kind = .working) -> Chat {
        Chat(id: id, localId: "local_" + id, title: title, kind: kind, line: "", activeAt: now - 90 * 24 * hour, focusedAt: 0)
    }

    @Test func theMergedViewKeepsOnlyRegularChatsThatNeedYouOrAreLive() {
        let layout = BoardLayout(manual: ["chat:moved"], pinned: [.chat("chat:pinned")])
        func shows(_ chat: Chat) -> Bool { ClaudeChats.showsInMerged(chat, layout: layout, now: now) }
        // A Claude Code chat always shows, however old.
        #expect(shows(code("old")))
        // A new reply: for three days.
        #expect(shows(regular("r1", updatedHoursAgo: 71, newReply: true)))
        #expect(!shows(regular("r2", updatedHoursAgo: 73, newReply: true)))
        // Read, and active in the last day.
        #expect(shows(regular("r3", updatedHoursAgo: 23)))
        #expect(!shows(regular("r4", updatedHoursAgo: 25)))
        // Old and read, but put somewhere by hand.
        #expect(shows(regular("pinned", updatedHoursAgo: 900)))
        #expect(shows(regular("moved", updatedHoursAgo: 900)))
        #expect(!shows(regular("neither", updatedHoursAgo: 900)))
    }

    @Test func eachViewListsItsOwnChats() {
        let all = [code("c1"), regular("fresh", updatedHoursAgo: 1), regular("stale", updatedHoursAgo: 500)]
        func ids(_ showing: Showing) -> [String] {
            ClaudeChats.visible(all, showing: showing, layout: BoardLayout(), now: now).map(\.id)
        }
        #expect(ids(.code) == ["c1"])
        #expect(ids(.chat) == ["chat:fresh", "chat:stale"])
        #expect(ids(.both) == ["c1", "chat:fresh"])
    }

    @Test func theChoiceOfViewIsSavedAndAnUnknownOneFallsBackToClaudeCode() {
        for showing in Showing.allCases { #expect(Showing.saved(showing.data) == showing) }
        #expect(Showing.saved(nil) == .code)
        #expect(Showing.saved(Data("{\"showing\": \"sideways\"}".utf8)) == .code)
        #expect(Showing.saved(Data("not json".utf8)) == .code)
        #expect(Showing.allCases == [.chat, .code, .both])
    }

    @Test func regularChatsGroupByTheirClaudeProjectAndNeverByTheirName() {
        // Two chats in the Claude project "Daily" share a card.
        let daily = [regular("d1", updatedHoursAgo: 1, project: "Daily"), regular("d2", updatedHoursAgo: 2, project: "Daily")]
        let layout = AutoFile.update(BoardLayout(), chats: daily, now: now)
        #expect(layout.groups.values.map(\.name) == ["Daily"])
        #expect(Set(layout.groups.values.first?.chats ?? []) == ["chat:d1", "chat:d2"])
        // Two chats whose names look like "project: task" or "[tag] project - task" stay loose: Claude made the names up.
        let named = [regular("n1", updatedHoursAgo: 1, name: "Orchard: pick a date"), regular("n2", updatedHoursAgo: 2, name: "Orchard: order trees"),
                     regular("n3", updatedHoursAgo: 3, name: "[side] orchard - prune"), regular("n4", updatedHoursAgo: 4, name: "[side] orchard - water")]
        let loose = AutoFile.update(BoardLayout(), chats: named, now: now)
        #expect(loose.groups.isEmpty)
        #expect(loose.top == [.chat("chat:n1"), .chat("chat:n2"), .chat("chat:n3"), .chat("chat:n4")])
        // The same names on Claude Code chats do group (the rule this must not break).
        let coded = [code("k1", "[side] orchard - prune"), code("k2", "[side] orchard - water")]
        #expect(AutoFile.update(BoardLayout(), chats: coded, now: now).groups.count == 1)
        // A Claude project with a dash in its name is still one project.
        let dashed = [regular("x1", updatedHoursAgo: 1, project: "Home - garden"), regular("x2", updatedHoursAgo: 2, project: "Home - garden")]
        #expect(AutoFile.update(BoardLayout(), chats: dashed, now: now).groups.count == 1)
    }

    @Test func oldRegularChatsArriveAtTheBottomAndFreshOnesOnTop() {
        let start = BoardLayout(top: [.chat("c1"), .chat("c2")])
        let chats = [code("c1"), code("c2"), regular("old1", updatedHoursAgo: 30), regular("old2", updatedHoursAgo: 60),
                     regular("fresh", updatedHoursAgo: 2)]
        let layout = AutoFile.update(start, chats: chats, now: now)
        #expect(layout.top == [.chat("chat:fresh"), .chat("c1"), .chat("c2"), .chat("chat:old1"), .chat("chat:old2")])
        // An old Claude Code chat the board has never seen still lands on top, as before.
        let late = AutoFile.update(start, chats: [code("c1"), code("c2"), code("c3")], now: now)
        #expect(late.top.first == .chat("c3"))
    }

    @Test func aCardOfRegularChatsSurvivesUntilTheirListHasBeenRead() {
        let start = BoardLayout(top: [.group("g"), .chat("c1")],
                                groups: ["g": ProjectGroup(id: "g", name: "Daily", chats: ["chat:d1", "chat:d2"])])
        // At launch only the Claude Code chats are known.
        let waiting = AutoFile.update(start, chats: [code("c1")], now: now, regularKnown: false)
        #expect(waiting.groups["g"]?.chats == ["chat:d1", "chat:d2"])
        // Once the list has been read and they really are gone, the card breaks up like any other.
        let known = AutoFile.update(start, chats: [code("c1")], now: now, regularKnown: true)
        #expect(known.groups["g"] == nil)
        // A card of Claude Code chats gets no such grace.
        let codeCard = BoardLayout(top: [.group("g")], groups: ["g": ProjectGroup(id: "g", name: "orchard", chats: ["k1", "k2"])])
        #expect(AutoFile.update(codeCard, chats: [code("c1")], now: now, regularKnown: false).groups["g"] == nil)
    }

    @Test func countsRegularRepliesApartFromClaudeCodeStatuses() {
        let chats = [code("q", kind: .question), code("m", kind: .yourMove), code("r", kind: .ready), code("w"),
                     regular("n1", updatedHoursAgo: 1, newReply: true), regular("n2", updatedHoursAgo: 2)]
        #expect(ClaudeChats.countsLine(chats.filter { $0.source == .code }, showing: .code) == "1 questions · 1 your move · 1 ready")
        #expect(ClaudeChats.countsLine(chats, showing: .both) == "1 questions · 1 your move · 1 ready · 1 new reply")
        #expect(ClaudeChats.countsLine(chats.filter { $0.source == .chat }, showing: .chat) == "1 new reply · 2 chats")
        // No new replies: the merged line reads exactly like the Claude Code one.
        #expect(ClaudeChats.countsLine([code("w"), regular("n2", updatedHoursAgo: 2)], showing: .both) == "0 questions · 0 your move · 0 ready")
    }

    @Test func aQuietChatNeverLeadsACard() {
        let quiet = regular("a", updatedHoursAgo: 1), fresh = regular("b", updatedHoursAgo: 2, newReply: true)
        let group = ProjectGroup(id: "g", name: "Daily", chats: [quiet.id, fresh.id])
        let card = Tree.card(group, chats: [quiet.id: quiet, fresh.id: fresh], children: [:])
        #expect(card?.lead?.id == fresh.id)
        let onlyQuiet = Tree.card(ProjectGroup(id: "g", name: "Daily", chats: [quiet.id]), chats: [quiet.id: quiet], children: [:])
        #expect(onlyQuiet?.lead == nil)
        #expect(!Kind.reported.contains(.quiet))
    }
}
