import Foundation

// Board search: which chats match what the person typed.
public enum Search {
    // Lowercase, accents dropped, and anything that isn't a letter or digit treated as a space,
    // so "client" finds "[client] bakery site - ..." and "cafe" finds "Café".
    static func words(_ text: String) -> [String] {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        return folded.split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    // The chats whose title or status line holds every word typed, in board order. Each word can be the start
    // of a longer one, so "bak" finds "bakery". A blank query keeps the board as it is. Matches are shown flat:
    // a side session that matches without its parent would otherwise be drawn under the wrong chat.
    // `said` is each chat's transcript words by chat id (see Transcript.swift): a word can also come from what was
    // written in the chat. A chat found that way shows the words around the match in place of its status line.
    public static func filter(_ chats: [Chat], query: String, said: [String: String] = [:]) -> [Chat] {
        let wanted = words(query)
        guard !wanted.isEmpty else { return chats }
        return chats.compactMap { chat in
            let have = words(chat.title + " " + chat.line)
            let outside = wanted.filter { word in !have.contains { $0.hasPrefix(word) } }
            var flat = chat
            flat.depth = 0
            if outside.isEmpty { return flat }
            guard let text = said[chat.id], outside.allSatisfy({ text.contains(" " + $0) }) else { return nil }
            if let around = Transcript.snippet(text, word: outside[0]) { flat.line = "Said: " + around }
            return flat
        }
    }
}
