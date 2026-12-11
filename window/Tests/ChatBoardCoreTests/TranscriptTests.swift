import Foundation
import Testing
@testable import ChatBoardCore

private func line(_ object: [String: Any]) -> Substring {
    Substring(String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self))
}

private func user(_ content: Any, meta: Bool = false) -> Substring {
    var object: [String: Any] = ["type": "user", "message": ["role": "user", "content": content]]
    if meta { object["isMeta"] = true }
    return line(object)
}

private func assistant(_ blocks: [[String: Any]], sidechain: Bool = false) -> Substring {
    line(["type": "assistant", "isSidechain": sidechain, "message": ["role": "assistant", "content": blocks]])
}

@Suite struct TranscriptTests {
    @Test func keepsWhatThePersonAndClaudeWrote() {
        var text = TranscriptText()
        Transcript.read(lines: [user("Can we add gluten-free croissants?"),
                                assistant([["type": "text", "text": "Yes. I added a **Croissants** section."]])],
                        into: &text)
        #expect(text.said.contains(" gluten "))
        #expect(text.said.contains(" croissants "))
        #expect(text.lastReply == "Yes. I added a **Croissants** section.")
    }

    // Tool calls, tool output, thinking, the app's reminders and side agents' lines say nothing the person wrote.
    @Test func leavesOutToolsThinkingRemindersAndSideAgents() {
        var text = TranscriptText()
        Transcript.read(lines: [
            user([["type": "tool_result", "content": "secretoutput"]]),
            assistant([["type": "tool_use", "name": "Bash", "input": ["command": "toolcommand"]],
                       ["type": "thinking", "thinking": "privatethought"]]),
            user("<system-reminder>remindertext</system-reminder>Please ship it"),
            user("metatext", meta: true),
            assistant([["type": "text", "text": "sidechainreply"]], sidechain: true),
            line(["type": "attachment", "text": "attachmenttext"]),
            Substring(#"{"type":"api-request-blob","message":{"role":"user","content":"blobtext"},"x":{"type":"user"}}"#),
            assistant([["type": "tool_use", "name": "Write", "input": ["content": "writtenfile"]]]),
        ], into: &text)
        for hidden in ["secretoutput", "toolcommand", "privatethought", "remindertext", "metatext", "sidechainreply",
                       "attachmenttext", "blobtext", "writtenfile"] {
            #expect(!text.said.contains(hidden), "\(hidden) should be left out")
        }
        #expect(text.said.contains(" please ship it "))
        #expect(text.lastReply == "")
    }

    @Test func readsInBatchesAndKeepsTheNewestReply() {
        var text = TranscriptText()
        Transcript.read(lines: [assistant([["type": "text", "text": "First answer"]])], into: &text)
        Transcript.read(lines: [user("next"), assistant([["type": "text", "text": "Second answer"]])], into: &text)
        #expect(text.lastReply == "Second answer")
        #expect(text.said.contains(" first answer ") && text.said.contains(" second answer "))
    }

    // Claude writes compact JSON, but spacing after the colons must not hide a line.
    @Test func spacedJSONStillCounts() {
        var text = TranscriptText()
        Transcript.read(lines: [#"{"type": "user", "message": {"role": "user", "content": "spaced words"}}"#], into: &text)
        #expect(text.said.contains(" spaced words "))
    }

    @Test func aMessageThatMentionsToolResultStillCounts() {
        var text = TranscriptText()
        Transcript.read(lines: [user(#"why did "tool_result" show up in the log"#)], into: &text)
        #expect(text.said.contains(" tool result show up "))
    }

    @Test func aBrokenLineIsSkipped() {
        var text = TranscriptText()
        Transcript.read(lines: ["{\"type\":\"user\", not json", user("still here")], into: &text)
        #expect(text.said.contains(" still here "))
    }

    @Test func keepsOnlyTheNewestText() {
        var text = TranscriptText()
        let long = String(repeating: "word ", count: TranscriptText.maxSaid / 4)
        Transcript.read(lines: [user("oldestmarker " + long), user("newestmarker")], into: &text)
        #expect(text.said.count <= TranscriptText.maxSaid + 1)
        #expect(text.said.contains(" newestmarker "))
        #expect(!text.said.contains("oldestmarker"))
    }

    @Test func theExcerptDropsMarkdownAndCutsAtAWord() {
        #expect(Transcript.excerpt("**Done.** See [the PR](https://x.y/1) and `main`.") == "Done. See the PR and main.")
        let cut = Transcript.excerpt(String(repeating: "alpha beta ", count: 60), limit: 40)
        #expect(cut.hasSuffix("…"))
        #expect(cut.count <= 41)
        #expect(!cut.contains("  "))
    }
}

@Suite struct SearchInsideChatsTests {
    private func make(_ id: String, _ title: String, line: String = "") -> Chat {
        Chat(id: id, localId: "local_" + id, title: title, kind: .yourMove, line: line, activeAt: 0, focusedAt: 0)
    }

    @Test func findsAWordSaidInsideTheChatAndShowsWhere() {
        let chats = [make("a", "[client] bakery site - fix the menu"), make("b", "[life] garage - shelving")]
        let said = ["a": " can we add gluten free croissants to the menu ", "b": " measure the back wall "]
        let found = Search.filter(chats, query: "croiss", said: said)
        #expect(found.map(\.id) == ["a"])
        #expect(found.first?.line.hasPrefix("Said: ") == true)
        #expect(found.first?.line.contains("croissants") == true)
    }

    // Each word can come from the title or from the chat; every word still has to be found somewhere.
    @Test func wordsCanMixTitleAndChatButAllMustMatch() {
        let chats = [make("a", "[client] bakery site - fix the menu")]
        let said = ["a": " gluten free croissants "]
        #expect(Search.filter(chats, query: "bakery croissants", said: said).count == 1)
        #expect(Search.filter(chats, query: "bakery muffins", said: said).isEmpty)
        // Two words only in the chat: both have to be there, not just one.
        #expect(Search.filter(chats, query: "croissants muffins", said: said).isEmpty)
        #expect(Search.filter(chats, query: "croissants gluten", said: said).count == 1)
    }

    // A title match keeps the chat's own line; a word only in the middle of a longer word doesn't count.
    @Test func aTitleMatchKeepsItsLineAndMidWordDoesNotMatch() {
        let chats = [make("a", "[client] bakery site - fix the menu", line: "Left: you pick a photo")]
        #expect(Search.filter(chats, query: "bakery", said: ["a": " croissants "]).first?.line == "Left: you pick a photo")
        #expect(Search.filter(chats, query: "oissant", said: ["a": " croissants "]).isEmpty)
    }

    @Test func noTranscriptMeansTitlesOnly() {
        #expect(Search.filter([make("a", "[client] bakery site")], query: "croissants").isEmpty)
    }
}
