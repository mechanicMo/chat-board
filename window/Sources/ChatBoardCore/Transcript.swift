import Foundation

// What the board keeps from a chat's transcript (~/.claude/projects/<folder>/<cli session id>.jsonl): the words the
// person and Claude wrote to each other, for search, and Claude's last reply, for the hover. Tool calls, tool output,
// thinking and the app's own reminders are left out. Research 2026-12-10: Claude's own search only matches titles
// (complaint 4), and people re-read every chat to find where it left off (complaint 6). Mo said yes, 2026-12-11.
public struct TranscriptText: Equatable, Sendable {
    // Every word written, folded the way Search folds a query, each with a space before and after, so
    // `said.contains(" " + word)` asks "does a word start with this?". Only the newest `maxSaid` characters are kept.
    public var said = " "
    // Claude's last written reply, as written.
    public var lastReply = ""
    public init() {}

    public static let maxSaid = 400_000
}

public enum Transcript {
    // Adds one batch of transcript lines (each a JSON object) to what was read before.
    public static func read(lines: [Substring], into text: inout TranscriptText) {
        var added: [String] = []
        for line in lines {
            // Cheap checks first, so the big lines are never parsed: copies of whole API requests, tool output and
            // tool-call-only lines are megabytes with none of the chat's own words. Inside written text quotes are
            // escaped (\"tool_result\"), so a person mentioning one still counts.
            guard hasType(line, "user") || hasType(line, "assistant"),
                  !line.contains("\"type\":\"api-request"),
                  !hasType(line, "tool_result"), !(hasType(line, "tool_use") && !hasType(line, "text")),
                  let object = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
                  object["isMeta"] as? Bool != true, object["isSidechain"] as? Bool != true,
                  let type = object["type"] as? String, type == "user" || type == "assistant",
                  let message = object["message"] as? [String: Any] else { continue }
            let written = writtenText(message["content"])
            guard !written.isEmpty else { continue }
            added.append(written)
            if type == "assistant" { text.lastReply = written }
        }
        guard !added.isEmpty else { return }
        text.said += Search.words(added.joined(separator: " ")).joined(separator: " ") + " "
        if text.said.count > TranscriptText.maxSaid {
            text.said = " " + String(text.said.suffix(TranscriptText.maxSaid))
        }
    }

    // Whether the line has `"type":"<value>"`, with or without a space after the colon.
    static func hasType(_ line: Substring, _ value: String) -> Bool {
        line.contains("\"type\":\"\(value)\"") || line.contains("\"type\": \"\(value)\"")
    }

    // The text a person or Claude wrote: a plain string, or the `text` blocks of a list (never tool use, tool results
    // or thinking), with the app's <system-reminder> and other tagged wrappers taken out.
    static func writtenText(_ content: Any?) -> String {
        let parts: [String]
        if let plain = content as? String {
            parts = [plain]
        } else if let blocks = content as? [[String: Any]] {
            parts = blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
        } else {
            parts = []
        }
        return parts.map(stripWrappers).filter { !$0.isEmpty }.joined(separator: "\n")
    }

    // Drops <tag>...</tag> blocks the app adds around reminders, command output and hook notes. Text the person
    // typed outside those blocks stays.
    static func stripWrappers(_ text: String) -> String {
        guard text.contains("<") else { return text.trimmingCharacters(in: .whitespacesAndNewlines) }
        let pattern = #"<([a-z][a-z0-9_-]*)(\s[^>]*)?>[\s\S]*?</\1>"#
        let stripped = text.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
        return stripped.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // A few words around the first place `word` starts a word in `said`, for showing why a chat matched.
    public static func snippet(_ said: String, word: String, around: Int = 6) -> String? {
        guard let hit = said.range(of: " " + word) else { return nil }
        let before = said[..<hit.lowerBound].split(separator: " ").suffix(around)
        let after = said[hit.lowerBound...].split(separator: " ").prefix(around + 1)
        let middle = (before + after).joined(separator: " ")
        return (before.count == around ? "…" : "") + middle + "…"
    }

    // Claude's last reply cut to about `limit` characters at a word, with markdown marks dropped, for the hover.
    public static func excerpt(_ reply: String, limit: Int = 280) -> String {
        var plain = reply.replacingOccurrences(of: #"[*_`#>]+"#, with: "", options: .regularExpression)
        plain = plain.replacingOccurrences(of: #"\[([^\]]+)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
        plain = plain.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        guard plain.count > limit else { return plain }
        let cut = plain.prefix(limit)
        let atWord = cut.lastIndex(of: " ").map { cut[..<$0] } ?? cut
        return atWord.trimmingCharacters(in: .punctuationCharacters.union(.whitespaces)) + "…"
    }
}
