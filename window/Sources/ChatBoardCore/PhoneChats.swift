import Foundation

// Chats started from the phone (Claude's Remote sessions, "Duet") run on this Mac as
// `claude --sdk-url .../cse_<id> --session-id cse_<id>`, so the mod writes their rows, but the app keeps no
// local_*.json record for them: their sidebar entry comes from the server. Without a record the board dropped them
// (Mo, 2026-11-25: 7 phone chats in Claude's sidebar, none on the board).
//
// The board builds a stand-in record for each one from two things on disk:
// - the chat's transcript, whose rename results carry the server's own id and title:
//   {"ccr":{"id":"session_<id>","title":"<title>",...}}
// - the running processes, so a phone chat shows only while its process is alive on this Mac.
public enum PhoneChats {
    // The `session_<id>` of every phone chat running here, from `ps -axo command` output.
    public static func liveSessions(ps: String) -> Set<String> {
        var found: Set<String> = []
        for line in ps.split(separator: "\n") where line.contains("--sdk-url") {
            let parts = line.split(separator: " ")
            guard let flag = parts.firstIndex(of: "--session-id"), flag + 1 < parts.count else { continue }
            let value = parts[flag + 1]
            guard value.hasPrefix("cse_") else { continue }
            found.insert("session_" + value.dropFirst(4))
        }
        return found
    }

    public struct Seen: Equatable, Sendable {
        public var sessionId: String?
        public var title: String?
        public var cwd: String?
        public var selfCalls: Set<String> = []   // tool_use ids whose answer describes this chat itself
        public init(sessionId: String? = nil, title: String? = nil, cwd: String? = nil) {
            self.sessionId = sessionId
            self.title = title
            self.cwd = cwd
        }
    }

    // Calls whose answer is about this chat: a rename, or get_session with no session_id (it describes the caller).
    // Everything else that answers with a ccr is about ANOTHER chat (create_session answers with the new side chat;
    // Mo, 2026-12-01: the upwork chat took its side chat's name and id, so the board showed it twice and its card
    // opened the side chat).
    static func isSelfCall(name: String, input: [String: Any]) -> Bool {
        if name.hasSuffix("__set_session_title") { return true }
        if name.hasSuffix("__get_session") { return (input["session_id"] as? String ?? "").isEmpty }
        return false
    }

    // Reads transcript lines (whole lines only) into `seen`: the latest confirmed rename and the latest cwd.
    // Only a rename the server answered counts, so a refused one never shows a title the sidebar doesn't have.
    public static func read(lines: some Sequence<Substring>, into seen: inout Seen) {
        for line in lines {
            let hasRename = line.contains("\\\"ccr\\\"")
            let hasCwd = line.contains("\"cwd\"")
            let hasCall = line.contains("set_session_title") || line.contains("get_session")
            guard hasRename || hasCwd || hasCall,
                  let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
            if let cwd = object["cwd"] as? String, !cwd.isEmpty { seen.cwd = cwd }
            if hasCall {
                for call in toolUses(object) where isSelfCall(name: call.name, input: call.input) { seen.selfCalls.insert(call.id) }
            }
            guard hasRename else { continue }
            // In its own folder the chat's id is known, so a ccr naming any other id is never this chat.
            let own = sessionId(fromCwd: seen.cwd)
            for (callId, text) in toolResultTexts(object) where seen.selfCalls.contains(callId) {
                guard let inner = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
                      let ccr = inner["ccr"] as? [String: Any],
                      let id = ccr["id"] as? String, id.hasPrefix("session_"), own == nil || id == own,
                      let title = ccr["title"] as? String, !title.isEmpty else { continue }
                seen.sessionId = id
                seen.title = title
            }
        }
    }

    private static func toolResultTexts(_ object: [String: Any]) -> [(String, String)] {
        guard let message = object["message"] as? [String: Any],
              let content = message["content"] as? [[String: Any]] else { return [] }
        var texts: [(String, String)] = []
        for block in content where block["type"] as? String == "tool_result" {
            let callId = block["tool_use_id"] as? String ?? ""
            if let text = block["content"] as? String { texts.append((callId, text)) }
            for part in block["content"] as? [[String: Any]] ?? [] {
                if let text = part["text"] as? String { texts.append((callId, text)) }
            }
        }
        return texts
    }

    private static func toolUses(_ object: [String: Any]) -> [(id: String, name: String, input: [String: Any])] {
        guard let message = object["message"] as? [String: Any],
              let content = message["content"] as? [[String: Any]] else { return [] }
        return content.compactMap { block in
            guard block["type"] as? String == "tool_use", let id = block["id"] as? String, let name = block["name"] as? String else { return nil }
            return (id, name, block["input"] as? [String: Any] ?? [:])
        }
    }

    // The `session_<id>` of a phone chat that runs in its own folder, `.../bridge-cse_<id>`, which Claude makes
    // for it. Nil for any other folder.
    public static func sessionId(fromCwd cwd: String?) -> String? {
        guard let last = cwd?.split(separator: "/").last, last.hasPrefix("bridge-cse_") else { return nil }
        let id = last.dropFirst("bridge-cse_".count)
        return id.isEmpty ? nil : "session_" + id
    }

    // A record shaped like the app's own, so `chat(record:row:)` treats a phone chat like any other.
    // Nil while its process isn't running here. A chat never renamed shows as "Untitled chat" until it is (Mo,
    // 2026-11-25: a phone chat opened with "New session" and never renamed was hidden), found by its own
    // folder; one that is unnamed and runs in a shared folder can't be matched to its process and stays hidden.
    // `server` is the row's `server` ({id, title}), which the chat's mod asks the server for (see register.tsx
    // saveServerSelf): it names chats that never renamed themselves, and finds unnamed ones in a shared folder.
    public static func record(cliSessionId: String, seen: Seen, live: Set<String>, lastActivityAt: Double,
                              server: [String: Any]? = nil) -> [String: Any]? {
        let serverId = (server?["id"] as? String).flatMap { $0.hasPrefix("session_") ? $0 : nil }
        guard let sessionId = seen.sessionId ?? sessionId(fromCwd: seen.cwd) ?? serverId, live.contains(sessionId) else { return nil }
        // The server's answer counts only for the same chat (a folder id and a server id must agree).
        let serverTitle = serverId == sessionId ? (server?["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } : nil
        return [
            "cliSessionId": cliSessionId,
            "sessionId": sessionId,
            "title": seen.title ?? serverTitle ?? "Untitled chat",
            "cwd": seen.cwd ?? "",
            "lastActivityAt": lastActivityAt,
            // Its name lives on the server, so only Claude's own menu can rename it (the mod's rename tool
            // takes local_ ids only).
            "titleSource": "user",
            "isPhone": true,
        ]
    }
}
