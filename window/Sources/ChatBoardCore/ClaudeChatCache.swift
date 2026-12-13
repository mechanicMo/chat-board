import Foundation

// Reads the list of regular Claude chats (the ones in Claude's Chat tab, not Claude Code) from the cache the Claude
// app keeps on this Mac. Read-only, no login and no network: the app saves the list it last loaded into its own
// browser storage, and this reads that file.
//
// Where it is (measured 2026-12-12, Claude 18.x):
//   ~/Library/Application Support/Claude/IndexedDB/https_claude.ai_0.indexeddb.leveldb
// A LevelDB folder (Chromium's IndexedDB). The entry named "react-query-cache" holds one V8-serialized object,
// Snappy-compressed: {timestamp, clientState: {queries: [{queryKey, state: {data}}]}}. The queries whose key starts
// "chat_conversation_list" hold the chats. A value too big to sit in the database is in a file of the sibling
// ".blob" folder, which the database points at.
//
// Everything here checks its bounds and throws on anything it doesn't understand, so a half-written file or a
// changed format reads as "no list" and never as a wrong one.
public enum ClaudeChatCache {
    public struct Unreadable: Error {}

    // MARK: Bytes

    static func varint(_ bytes: [UInt8], _ at: inout Int) throws -> UInt64 {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        while true {
            guard at < bytes.count, shift < 64 else { throw Unreadable() }
            let byte = bytes[at]
            at += 1
            result |= UInt64(byte & 0x7f) << shift
            if byte < 0x80 { return result }
            shift += 7
        }
    }

    static func size(_ bytes: [UInt8], _ at: inout Int) throws -> Int {
        let value = try varint(bytes, &at)
        guard value <= 1 << 28 else { throw Unreadable() }
        return Int(value)
    }

    static func little(_ bytes: [UInt8], _ at: Int, count: Int) throws -> UInt64 {
        guard at >= 0, at + count <= bytes.count else { throw Unreadable() }
        var value: UInt64 = 0
        for index in 0..<count { value |= UInt64(bytes[at + index]) << (8 * UInt64(index)) }
        return value
    }

    // MARK: Snappy

    // Snappy's raw block format: a length, then literals and copies of bytes already written.
    static func unsnappy(_ bytes: [UInt8], from start: Int = 0, to limit: Int? = nil) throws -> [UInt8] {
        let end = limit ?? bytes.count
        guard start >= 0, end <= bytes.count, start <= end else { throw Unreadable() }
        var at = start
        let length = try size(bytes, &at)
        var out: [UInt8] = []
        out.reserveCapacity(length)
        while at < end {
            let tag = bytes[at]
            at += 1
            if tag & 3 == 0 {
                var count = Int(tag >> 2)
                if count >= 60 {
                    let width = count - 59
                    count = Int(try little(bytes, at, count: width))
                    at += width
                }
                count += 1
                guard at + count <= end else { throw Unreadable() }
                out.append(contentsOf: bytes[at..<(at + count)])
                at += count
                continue
            }
            var count = 0, offset = 0
            switch tag & 3 {
            case 1:
                count = Int((tag >> 2) & 7) + 4
                offset = Int(tag >> 5) << 8 | Int(try little(bytes, at, count: 1))
                at += 1
            case 2:
                count = Int(tag >> 2) + 1
                offset = Int(try little(bytes, at, count: 2))
                at += 2
            default:
                count = Int(tag >> 2) + 1
                offset = Int(try little(bytes, at, count: 4))
                at += 4
            }
            guard offset > 0, offset <= out.count, out.count + count <= length else { throw Unreadable() }
            // One byte at a time: a copy may overlap what it is writing (that is how Snappy repeats a run).
            let from = out.count - offset
            for index in 0..<count { out.append(out[from + index]) }
        }
        guard out.count == length else { throw Unreadable() }
        return out
    }

    // MARK: LevelDB

    // One write the database holds: a key, when it was written (higher is newer), and the value, or nil for a delete.
    struct Write {
        let key: [UInt8]
        let sequence: UInt64
        let value: [UInt8]?
    }

    // The entries of one block of a table file: keys share their start with the key before.
    static func entries(_ block: [UInt8], _ visit: (_ key: [UInt8], _ value: Range<Int>) throws -> Void) throws {
        guard block.count >= 4 else { throw Unreadable() }
        let restarts = Int(try little(block, block.count - 4, count: 4))
        let end = block.count - 4 - 4 * restarts
        guard restarts >= 0, end >= 0 else { throw Unreadable() }
        var at = 0
        var key: [UInt8] = []
        while at < end {
            let shared = try size(block, &at), unshared = try size(block, &at), length = try size(block, &at)
            guard shared <= key.count, at + unshared + length <= end else { throw Unreadable() }
            key.removeSubrange(shared...)
            key.append(contentsOf: block[at..<(at + unshared)])
            at += unshared
            try visit(key, at..<(at + length))
            at += length
        }
    }

    static func block(_ file: [UInt8], offset: Int, size: Int) throws -> [UInt8] {
        guard offset >= 0, size >= 0, offset + size < file.count else { throw Unreadable() }
        switch file[offset + size] {
        case 0: return Array(file[offset..<(offset + size)])
        case 1: return try unsnappy(file, from: offset, to: offset + size)
        default: throw Unreadable()
        }
    }

    static let tableMagic: [UInt8] = [0x57, 0xfb, 0x80, 0x8b, 0x24, 0x75, 0x47, 0xdb]

    // A table file (.ldb): data blocks, an index of them, and a footer that says where the index is.
    static func table(_ file: [UInt8], wanted: ([UInt8]) -> Bool, _ visit: (Write) -> Void) throws {
        guard file.count >= 48, Array(file[(file.count - 8)...]) == tableMagic else { throw Unreadable() }
        var at = file.count - 48
        _ = try varint(file, &at)
        _ = try varint(file, &at)
        let indexOffset = try size(file, &at), indexSize = try size(file, &at)
        let index = try block(file, offset: indexOffset, size: indexSize)
        var blocks: [(offset: Int, size: Int)] = []
        try entries(index) { _, value in
            var at = value.lowerBound
            blocks.append((try size(index, &at), try size(index, &at)))
        }
        for place in blocks {
            let data = try block(file, offset: place.offset, size: place.size)
            try entries(data) { key, value in
                guard key.count >= 8 else { throw Unreadable() }
                let user = Array(key[..<(key.count - 8)])
                guard wanted(user) else { return }
                let trailer = try little(key, key.count - 8, count: 8)
                visit(Write(key: user, sequence: trailer >> 8, value: trailer & 0xff == 1 ? Array(data[value]) : nil))
            }
        }
    }

    // A log file (.log): the newest writes, not yet in a table. Records are cut into 32 KB blocks; a torn record at
    // the end (the app is writing it right now) is skipped.
    static func log(_ file: [UInt8], wanted: ([UInt8]) -> Bool, _ visit: (Write) -> Void) {
        func batch(_ bytes: [UInt8]) {
            guard let sequence = try? little(bytes, 0, count: 8), let count = try? little(bytes, 8, count: 4) else { return }
            var at = 12
            for index in 0..<count {
                guard at < bytes.count else { return }
                let kind = bytes[at]
                at += 1
                guard let keyLength = try? size(bytes, &at), at + keyLength <= bytes.count else { return }
                let key = Array(bytes[at..<(at + keyLength)])
                at += keyLength
                var value: [UInt8]?
                if kind == 1 {
                    guard let length = try? size(bytes, &at), at + length <= bytes.count else { return }
                    if wanted(key) { value = Array(bytes[at..<(at + length)]) }
                    at += length
                } else if kind != 0 {
                    return
                }
                if wanted(key) { visit(Write(key: key, sequence: sequence + index, value: value)) }
            }
        }
        var at = 0
        var pending: [UInt8]?
        while at + 7 <= file.count {
            let left = 32768 - at % 32768
            if left < 7 { at += left; continue }
            let length = Int(file[at + 4]) | Int(file[at + 5]) << 8
            let kind = file[at + 6]
            if kind == 0, length == 0 { at += left; continue }
            guard length <= left - 7, at + 7 + length <= file.count else { return }
            let data = file[(at + 7)..<(at + 7 + length)]
            at += 7 + length
            switch kind {
            case 1: batch(Array(data)); pending = nil
            case 2: pending = Array(data)
            case 3: pending?.append(contentsOf: data)
            case 4:
                if var whole = pending { whole.append(contentsOf: data); batch(whole) }
                pending = nil
            default: pending = nil
            }
        }
    }

    // The newest value of every wanted key across the folder's tables and logs. A key whose newest write is a
    // delete is left out. A table that can't be read fails the whole read: its keys could be the newest.
    static func newest(inFolder folder: String, wanted: ([UInt8]) -> Bool) throws -> [[UInt8]: [UInt8]] {
        var best: [[UInt8]: Write] = [:]
        let keep = { (write: Write) in
            if let have = best[write.key], have.sequence >= write.sequence { return }
            best[write.key] = write
        }
        let names = try FileManager.default.contentsOfDirectory(atPath: folder)
        for name in names where name.hasSuffix(".ldb") || name.hasSuffix(".log") {
            guard let data = FileManager.default.contents(atPath: folder + "/" + name) else {
                // A table can be deleted between the listing and the read (the database tidies itself).
                continue
            }
            let file = [UInt8](data)
            if name.hasSuffix(".ldb") { try table(file, wanted: wanted, keep) } else { log(file, wanted: wanted, keep) }
        }
        return best.compactMapValues(\.value)
    }

    // MARK: IndexedDB keys

    // Chromium starts every key with which database, store and index it belongs to. Index 1 is the store's own
    // values and index 3 points at values kept in files.
    struct KeyPlace: Equatable {
        let database: UInt64, store: UInt64, index: UInt64
        let rest: [UInt8]
    }

    static func place(_ key: [UInt8]) -> KeyPlace? {
        guard let first = key.first else { return nil }
        let widths = [Int(first >> 5) + 1, Int((first >> 2) & 7) + 1, Int(first & 3) + 1]
        var at = 1
        var ids: [UInt64] = []
        for width in widths {
            guard let id = try? little(key, at, count: width) else { return nil }
            ids.append(id)
            at += width
        }
        return KeyPlace(database: ids[0], store: ids[1], index: ids[2], rest: Array(key[at...]))
    }

    // A text key as the database writes it: a 1, the length, then the text two bytes a letter, high byte first.
    static func textKey(_ text: String) -> [UInt8] {
        let units = Array(text.utf16)
        var out: [UInt8] = [1]
        var length = units.count
        repeat {
            out.append(UInt8(length & 0x7f) | (length > 0x7f ? 0x80 : 0))
            length >>= 7
        } while length > 0
        for unit in units { out += [UInt8(unit >> 8), UInt8(unit & 0xff)] }
        return out
    }

    // MARK: V8 values

    // What JavaScript saved, as plain Swift values: [String: Any], [Any], String, Double, Bool, NSNull.
    struct Value {
        let bytes: [UInt8]
        var at = 0
        var seen: [Any] = []
        var depth = 0

        mutating func header() throws {
            // "ff <version>" once or twice (the page's wrapper, then V8's own), and the wrapper's 13-byte trailer note.
            while at < bytes.count, bytes[at] == 0xff {
                at += 1
                _ = try ClaudeChatCache.varint(bytes, &at)
                if at < bytes.count, bytes[at] == 0xfe { at += 13 }
            }
        }

        mutating func text(_ encoding: String.Encoding, _ length: Int) throws -> String {
            guard length >= 0, at + length <= bytes.count,
                  let made = String(bytes: bytes[at..<(at + length)], encoding: encoding) else { throw Unreadable() }
            at += length
            return made
        }

        mutating func double() throws -> Double {
            let bits = try ClaudeChatCache.little(bytes, at, count: 8)
            at += 8
            return Double(bitPattern: bits)
        }

        mutating func name() throws -> String {
            let key = try read()
            if let key = key as? String { return key }
            if let key = key as? Double { return String(Int(key)) }
            throw Unreadable()
        }

        mutating func read() throws -> Any {
            depth += 1
            defer { depth -= 1 }
            guard depth < 200 else { throw Unreadable() }
            while at < bytes.count, bytes[at] == 0 { at += 1 }   // padding before two-byte text
            guard at < bytes.count else { throw Unreadable() }
            let tag = bytes[at]
            at += 1
            switch tag {
            case UInt8(ascii: "o"):
                let slot = seen.count
                seen.append(NSNull())
                var object: [String: Any] = [:]
                while true {
                    guard at < bytes.count else { throw Unreadable() }
                    if bytes[at] == UInt8(ascii: "{") { break }
                    let key = try name()
                    object[key] = try read()
                }
                at += 1
                _ = try ClaudeChatCache.varint(bytes, &at)
                seen[slot] = object
                return object
            case UInt8(ascii: "A"):
                let slot = seen.count
                seen.append(NSNull())
                let count = try ClaudeChatCache.size(bytes, &at)
                var list: [Any] = []
                for _ in 0..<count { list.append(try read()) }
                while true {
                    guard at < bytes.count else { throw Unreadable() }
                    if bytes[at] == UInt8(ascii: "$") { break }
                    _ = try name()
                    _ = try read()
                }
                at += 1
                _ = try ClaudeChatCache.varint(bytes, &at)
                _ = try ClaudeChatCache.varint(bytes, &at)
                seen[slot] = list
                return list
            case UInt8(ascii: "a"):
                let slot = seen.count
                seen.append(NSNull())
                let count = try ClaudeChatCache.size(bytes, &at)
                var holes: [String: Any] = [:]
                while true {
                    guard at < bytes.count else { throw Unreadable() }
                    if bytes[at] == UInt8(ascii: "@") { break }
                    let key = try name()
                    holes[key] = try read()
                }
                at += 1
                _ = try ClaudeChatCache.varint(bytes, &at)
                _ = try ClaudeChatCache.varint(bytes, &at)
                let list: [Any] = (0..<count).map { holes[String($0)] ?? NSNull() }
                seen[slot] = list
                return list
            case UInt8(ascii: "\""):
                return try text(.isoLatin1, try ClaudeChatCache.size(bytes, &at))
            case UInt8(ascii: "c"):
                return try text(.utf16LittleEndian, try ClaudeChatCache.size(bytes, &at))
            case UInt8(ascii: "S"):
                return try text(.utf8, try ClaudeChatCache.size(bytes, &at))
            case UInt8(ascii: "I"):
                let zigzag = try ClaudeChatCache.varint(bytes, &at)
                return Double(Int64(zigzag >> 1) ^ -Int64(zigzag & 1))
            case UInt8(ascii: "U"):
                return Double(try ClaudeChatCache.varint(bytes, &at))
            case UInt8(ascii: "N"):
                return try double()
            case UInt8(ascii: "D"):
                let date = try double()
                seen.append(date)
                return date
            case UInt8(ascii: "T"): return true
            case UInt8(ascii: "F"): return false
            case UInt8(ascii: "_"), UInt8(ascii: "0"), UInt8(ascii: "-"): return NSNull()
            case UInt8(ascii: "^"):
                let index = try ClaudeChatCache.size(bytes, &at)
                guard index < seen.count else { throw Unreadable() }
                return seen[index]
            case UInt8(ascii: "B"):
                // Raw bytes (and the note of how they are viewed): nothing the chat list uses.
                let length = try ClaudeChatCache.size(bytes, &at)
                guard at + length <= bytes.count else { throw Unreadable() }
                at += length
                seen.append(NSNull())
                if at < bytes.count, bytes[at] == UInt8(ascii: "V") {
                    at += 2
                    _ = try ClaudeChatCache.varint(bytes, &at)
                    _ = try ClaudeChatCache.varint(bytes, &at)
                    if at < bytes.count, bytes[at] < 0x20 { _ = try ClaudeChatCache.varint(bytes, &at) }
                }
                return NSNull()
            default:
                throw Unreadable()
            }
        }
    }

    // A stored value: a version number, then either the object itself, a Snappy-compressed one ("ff 11 02"), or a
    // note that it sits in a file ("ff 11 01", then its size and which of the entry's files).
    enum Stored: Equatable {
        case here([UInt8])
        case inFile(index: Int)
    }

    static func stored(_ value: [UInt8]) throws -> Stored {
        var at = 0
        _ = try varint(value, &at)
        return try unwrapped(Array(value[at...]))
    }

    static func unwrapped(_ body: [UInt8]) throws -> Stored {
        guard body.count >= 3, body[0] == 0xff, body[1] == 0x11 else { return .here(body) }
        switch body[2] {
        case 2: return .here(try unsnappy(body, from: 3))
        case 1:
            var at = 3
            _ = try varint(body, &at)
            return .inFile(index: try size(body, &at))
        default: throw Unreadable()
        }
    }

    // The file numbers an entry's values are kept under: each is a kind (0 = a plain file of bytes), its number,
    // its type as text, and its size.
    static func fileNumbers(_ value: [UInt8]) throws -> [UInt64] {
        var at = 0
        var numbers: [UInt64] = []
        while at < value.count {
            guard value[at] == 0 else { throw Unreadable() }
            at += 1
            numbers.append(try varint(value, &at))
            let letters = try size(value, &at)
            at += letters * 2
            _ = try varint(value, &at)
            guard at <= value.count else { throw Unreadable() }
        }
        return numbers
    }

    static func decode(_ bytes: [UInt8]) throws -> Any {
        var value = Value(bytes: bytes)
        try value.header()
        return try value.read()
    }

    // MARK: The chat list

    public static let entryName = "react-query-cache"

    // The saved object under `name` in the database at `folder` (the ".leveldb" folder), or nil when it isn't there.
    public static func object(named name: String = entryName, inFolder folder: String) throws -> Any? {
        let wantedRest = textKey(name)
        let found = try newest(inFolder: folder) { key in
            guard let place = place(key) else { return false }
            return (place.index == 1 || place.index == 3) && place.store != 0 && place.rest == wantedRest
        }
        // More than one database could hold an entry of this name: the biggest value is the cache.
        let values = found.compactMap { key, value -> (KeyPlace, [UInt8])? in
            place(key).flatMap { $0.index == 1 ? ($0, value) : nil }
        }
        guard let (where_, value) = values.max(by: { $0.1.count < $1.1.count }) else { return nil }
        switch try stored(value) {
        case .here(let bytes):
            return try decode(bytes)
        case .inFile(let index):
            let pointer = found.first { key, _ in
                place(key).map { $0.index == 3 && $0.database == where_.database && $0.store == where_.store } ?? false
            }
            guard let pointer, case let numbers = try fileNumbers(pointer.value), index < numbers.count else { throw Unreadable() }
            let number = numbers[index]
            let blobs = (folder as NSString).deletingPathExtension + ".blob"
            let path = String(format: "%@/%llx/%02llx/%llx", blobs, where_.database, (number >> 8) & 0xff, number)
            guard let data = FileManager.default.contents(atPath: path),
                  case .here(let bytes) = try unwrapped([UInt8](data)) else { throw Unreadable() }
            return try decode(bytes)
        }
    }

    // The chats in a saved cache object: every "chat_conversation_list" query's rows, each chat once (its newest copy).
    public static func rows(in cache: Any?) -> [[String: Any]] {
        guard let root = cache as? [String: Any], let client = root["clientState"] as? [String: Any],
              let queries = client["queries"] as? [Any] else { return [] }
        var byId: [String: [String: Any]] = [:]
        var order: [String] = []
        for case let query as [String: Any] in queries {
            guard let key = query["queryKey"] as? [Any], key.first as? String == "chat_conversation_list",
                  let data = (query["state"] as? [String: Any])?["data"] as? [String: Any] else { continue }
            let pages = (data["pages"] as? [Any])?.compactMap { ($0 as? [String: Any])?["data"] as? [Any] } ?? []
            let lists = pages + ((data["data"] as? [Any]).map { [$0] } ?? [])
            for case let row as [String: Any] in lists.joined() {
                guard let id = row["uuid"] as? String, !id.isEmpty else { continue }
                if let have = byId[id], (have["updated_at"] as? String ?? "") >= (row["updated_at"] as? String ?? "") { continue }
                if byId[id] == nil { order.append(id) }
                byId[id] = row
            }
        }
        return order.compactMap { byId[$0] }
    }

    // The regular chats Claude has saved on this Mac, or nil when the cache can't be read (missing, half-written,
    // or a format this doesn't know).
    public static func chatRows(inFolder folder: String) -> [[String: Any]]? {
        guard let cache = try? object(inFolder: folder) else { return nil }
        return rows(in: cache)
    }
}
