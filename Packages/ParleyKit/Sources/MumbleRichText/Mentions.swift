import Foundation

/// "@name" in chat messages: completing it while typing, and finding our name in what others
/// write. Mumble has no mentions of its own; they are plain text.
public enum Mentions {
    /// The "@…" being typed right before the cursor (an offset in characters): its range, from
    /// the "@" to the cursor, and what is typed after the "@". Only at the start of the text or
    /// after a space or line break, so e-mail addresses don't count.
    public static func typing(in text: String, cursor: Int) -> (range: Range<Int>, typed: String)? {
        let characters = Array(text)
        guard cursor >= 1, cursor <= characters.count else { return nil }
        var start = cursor - 1
        while start >= 0, characters[start] != "@" {
            if characters[start].isWhitespace { return nil }
            start -= 1
        }
        guard start >= 0, start == 0 || characters[start - 1].isWhitespace else { return nil }
        return (start..<cursor, String(characters[(start + 1)..<cursor]))
    }

    /// Names that fit what is typed after "@": first those starting with it, then those
    /// containing it, each alphabetically. Case and accents don't matter.
    public static func suggestions(for typed: String, among names: [String]) -> [String] {
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        let sorted = names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        guard !typed.isEmpty else { return sorted }
        let starting = sorted.filter { $0.range(of: typed, options: options.union(.anchored)) != nil }
        let containing = sorted.filter { !starting.contains($0) && $0.range(of: typed, options: options) != nil }
        return starting + containing
    }

    /// Replaces the "@…" being typed (`range`, as `typing` found it) with "@name " and returns
    /// the text and the cursor after it.
    public static func complete(_ text: String, range: Range<Int>, with name: String) -> (text: String, cursor: Int) {
        var characters = Array(text)
        let inserted = Array("@\(name) ")
        // Don't double the space if one follows already.
        let end = range.upperBound < characters.count && characters[range.upperBound] == " "
            ? range.upperBound + 1 : range.upperBound
        characters.replaceSubrange(range.lowerBound..<end, with: inserted)
        return (String(characters), range.lowerBound + inserted.count)
    }

    /// Whether the text names `name` as a whole word, with or without "@" (case-insensitive):
    /// "Kelvin" in "hi kelvin!", but not in "Kelvins".
    public static func mention(of name: String, in text: String) -> Bool {
        guard !name.isEmpty else { return false }
        var searchStart = text.startIndex
        while let found = text.range(of: name, options: [.caseInsensitive, .diacriticInsensitive], range: searchStart..<text.endIndex) {
            let before = found.lowerBound > text.startIndex ? text[text.index(before: found.lowerBound)] : nil
            let after = found.upperBound < text.endIndex ? text[found.upperBound] : nil
            if !isWordCharacter(before), !isWordCharacter(after) { return true }
            searchStart = found.upperBound
        }
        return false
    }

    private static func isWordCharacter(_ character: Character?) -> Bool {
        guard let character else { return false }
        return character.isLetter || character.isNumber || character == "_"
    }
}
