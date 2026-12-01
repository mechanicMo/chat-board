import Foundation
import Testing
@testable import ChatBoardCore

private func encode(_ object: [String: Any]) -> Substring {
    Substring(String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self))
}

// The assistant line that makes a call, in the shape Claude writes.
private func callLine(_ callId: String, tool: String, input: [String: Any] = [:]) -> Substring {
    encode(["type": "assistant", "message": ["role": "assistant", "content": [["type": "tool_use", "id": callId, "name": tool, "input": input]]]])
}

// Its answer: a tool result whose text is the tool's JSON, carrying a ccr session.
private func resultLine(_ callId: String, id: String, title: String, cwd: String) -> Substring {
    let ccr: [String: Any] = ["ccr": ["id": id, "title": title, "session_status": "SESSION_STATUS_RUNNING"]]
    let answer = String(decoding: try! JSONSerialization.data(withJSONObject: ccr), as: UTF8.self)
    return encode(["type": "user", "cwd": cwd,
                   "message": ["role": "user", "content": [["tool_use_id": callId, "type": "tool_result",
                                                             "content": [["type": "text", "text": answer]]]]]])
}

private var calls = 0
// A rename the chat made of itself: the call, then the server's answer.
private func renameLine(id: String, title: String, cwd: String = "/Users/me/work") -> [Substring] {
    calls += 1
    let callId = "toolu_r\(calls)"
    return [callLine(callId, tool: "mcp__claude-code-remote__set_session_title", input: ["session_id": id, "title": title]),
            resultLine(callId, id: id, title: title, cwd: cwd)]
}

private func errorLine() -> Substring {
    let object: [String: Any] = [
        "type": "user", "cwd": "/Users/me/work",
        "message": ["role": "user", "content": [["tool_use_id": "toolu_2", "type": "tool_result", "is_error": true,
                                                  "content": [["type": "text", "text": "The person declined the rename."]]]]],
    ]
    return Substring(String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self))
}

private let ps = """
COMMAND
/Applications/Claude.app/Contents/MacOS/Claude
/Users/me/.local/share/claude/versions/2.1.326 --print --sdk-url https://api.anthropic.com/v1/code/sessions/cse_01AbC --session-id cse_01AbC --input-format stream-json
/Users/me/.local/share/claude/versions/2.1.326 --print --session-id 4b0c2f1e-0000-4000-8000-000000000000
"""

@Suite struct PhoneChatsTests {
    @Test func liveSessionsComeFromSdkProcessesOnly() {
        #expect(PhoneChats.liveSessions(ps: ps) == ["session_01AbC"])
    }

    @Test func titleIsTheLatestRenameTheServerConfirmed() {
        var seen = PhoneChats.Seen()
        PhoneChats.read(lines: renameLine(id: "session_01AbC", title: "[BBM] demo - first")
                                + renameLine(id: "session_01AbC", title: "[BBM] demo - \"second\" name", cwd: "/Users/me/work/app")
                                + [errorLine()], into: &seen)
        #expect(seen.sessionId == "session_01AbC")
        #expect(seen.title == "[BBM] demo - \"second\" name")
        #expect(seen.cwd == "/Users/me/work")
    }

    @Test func aChatShowsOnlyWhileItsProcessRuns() {
        var seen = PhoneChats.Seen()
        PhoneChats.read(lines: renameLine(id: "session_01AbC", title: "[life] demo - phone chat"), into: &seen)
        let record = PhoneChats.record(cliSessionId: "cli-1", seen: seen, live: ["session_01AbC"], lastActivityAt: 5)
        #expect(record?["sessionId"] as? String == "session_01AbC")
        #expect(record?["title"] as? String == "[life] demo - phone chat")
        #expect(PhoneChats.record(cliSessionId: "cli-1", seen: seen, live: ["session_other"], lastActivityAt: 5) == nil)
        // Fed through the same path as the app's own records, it becomes a chat that opens by its session_ id
        // and renames through Claude's menu.
        let made = chat(record: record!, row: ["phase": "idle"], privateFolders: [])
        #expect(made?.localId == "session_01AbC")
        #expect(made?.nameIsPersons == true)
        // It is marked as a phone chat, so its row draws the phone icon; an ordinary chat is not.
        #expect(made?.isPhone == true)
        var plain = record!
        plain["isPhone"] = nil
        #expect(chat(record: plain, row: ["phase": "idle"], privateFolders: [])?.isPhone == false)
    }

    @Test func anUnnamedChatInASharedFolderHasNoRecord() {
        var seen = PhoneChats.Seen()
        PhoneChats.read(lines: [errorLine()], into: &seen)
        #expect(PhoneChats.record(cliSessionId: "cli-1", seen: seen, live: ["session_01AbC"], lastActivityAt: 5) == nil)
    }

    @Test func anUnnamedChatInItsOwnFolderShowsAsUntitled() {
        let seen = PhoneChats.Seen(cwd: "/Users/me/work/.claude/worktrees/bridge-cse_01AbC")
        let record = PhoneChats.record(cliSessionId: "cli-1", seen: seen, live: ["session_01AbC"], lastActivityAt: 5)
        #expect(record?["sessionId"] as? String == "session_01AbC")
        #expect(record?["title"] as? String == "Untitled chat")
        #expect(PhoneChats.record(cliSessionId: "cli-1", seen: seen, live: ["session_other"], lastActivityAt: 5) == nil)
        #expect(PhoneChats.sessionId(fromCwd: "/Users/me/work/bridge-cse_") == nil)
    }

    // 2026-12-01: the upwork chat started a side chat; create_session's answer carried the side chat's ccr, and the
    // board gave the upwork chat that name AND id (two cards named "fix go-ahead button", one opening the wrong chat).
    @Test func aChatNeverTakesTheNameOfAnotherChatItStartedOrLookedUp() {
        let shared = "/Users/me/work"
        var seen = PhoneChats.Seen()
        PhoneChats.read(lines: renameLine(id: "session_01Parent", title: "[client] upwork - get oriented", cwd: shared)
                        + [callLine("toolu_c", tool: "mcp__claude-code-remote__create_session", input: ["title": "side"]),
                           resultLine("toolu_c", id: "session_01Child", title: "[BBM] chat board - fix go-ahead button", cwd: shared),
                           callLine("toolu_g", tool: "mcp__claude-code-remote__get_session", input: ["session_id": "session_01Other"]),
                           resultLine("toolu_g", id: "session_01Other", title: "Let's talk about my LinkedIn employee", cwd: shared)],
                        into: &seen)
        #expect(seen.sessionId == "session_01Parent")
        #expect(seen.title == "[client] upwork - get oriented")
    }

    // get_session with no id describes the caller itself, so it names the chat (one never renamed in its transcript).
    @Test func askingTheServerAboutItselfNamesTheChat() {
        let own = "/Users/me/work/.claude/worktrees/bridge-cse_01AbC"
        var seen = PhoneChats.Seen()
        PhoneChats.read(lines: [callLine("toolu_s", tool: "mcp__claude-code-remote__get_session"),
                                resultLine("toolu_s", id: "session_01AbC", title: "[BBM] chat board - fix go-ahead button", cwd: own)],
                        into: &seen)
        #expect(seen.title == "[BBM] chat board - fix go-ahead button")
        // In its own folder, even a rename answer naming another id is not this chat.
        PhoneChats.read(lines: renameLine(id: "session_01Elsewhere", title: "someone else", cwd: own), into: &seen)
        #expect(seen.title == "[BBM] chat board - fix go-ahead button")
        #expect(seen.sessionId == "session_01AbC")
    }

    // The mod saves the server's own answer for a chat that never renamed itself (the LinkedIn chat, 2026-12-01).
    @Test func theServersNameShowsForAChatThatNeverRenamedItself() {
        let own = PhoneChats.Seen(cwd: "/Users/me/work/.claude/worktrees/bridge-cse_01AbC")
        let server: [String: Any] = ["id": "session_01AbC", "title": "Let's talk about my LinkedIn employee", "at": 5.0]
        #expect(PhoneChats.record(cliSessionId: "c", seen: own, live: ["session_01AbC"], lastActivityAt: 5, server: server)?["title"] as? String
                == "Let's talk about my LinkedIn employee")
        // A server answer for another id never names this chat.
        let other: [String: Any] = ["id": "session_01Zzz", "title": "someone else"]
        #expect(PhoneChats.record(cliSessionId: "c", seen: own, live: ["session_01AbC"], lastActivityAt: 5, server: other)?["title"] as? String
                == "Untitled chat")
        // In a shared folder the server's id is what finds the chat at all.
        let shared = PhoneChats.Seen(cwd: "/Users/me/work")
        let found = PhoneChats.record(cliSessionId: "c", seen: shared, live: ["session_01AbC"], lastActivityAt: 5, server: server)
        #expect(found?["sessionId"] as? String == "session_01AbC")
        #expect(found?["title"] as? String == "Let's talk about my LinkedIn employee")
    }
}
