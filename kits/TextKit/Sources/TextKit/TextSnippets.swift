import Foundation

/// Small, pure helpers for showing and saving held text.
public enum TextSnippets {
    /// The text as one line of a row: runs of whitespace and line breaks become one space, and
    /// past `limit` characters it ends in an ellipsis. The row's own drawing truncates to its
    /// width; the limit only keeps a megabyte of JSON from being laid out to show 60 characters.
    public static func oneLine(_ text: String, limit: Int = 160) -> String {
        var out = ""
        var count = 0
        var pendingSpace = false
        for ch in text {
            if ch.isWhitespace || ch.isNewline {
                pendingSpace = !out.isEmpty
                continue
            }
            if count == limit { return out + "\u{2026}" }
            if pendingSpace { out.append(" "); count += 1; pendingSpace = false }
            out.append(ch)
            count += 1
        }
        return out
    }

    /// The name a Save panel proposes for the text: its first five words, without the characters
    /// a file name cannot hold, ending in ".txt" ("Meeting notes for Thursday the.txt"); "Text.txt"
    /// for text with no words.
    public static func suggestedFileName(for text: String, words: Int = 5) -> String {
        var picked: [String] = []
        text.enumerateSubstrings(in: text.startIndex..., options: .byWords) { word, _, _, stop in
            guard let word else { return }
            picked.append(word)
            if picked.count == words { stop = true }
        }
        let name = picked.joined(separator: " ")
            .components(separatedBy: CharacterSet(charactersIn: "/:\\")).joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let stem = name.isEmpty ? "Text" : String(name.prefix(80))
        return stem + ".txt"
    }
}
