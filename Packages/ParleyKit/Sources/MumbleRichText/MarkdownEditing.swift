import Foundation

/// What Return does in the Markdown message input: continue a list (or quote), end it, or
/// send. Positions are character offsets.
public enum MarkdownEditing {
    public enum ReturnResult: Equatable {
        /// Not in a list: send the message.
        case send
        /// The text changed; put the cursor here.
        case edit(text: String, cursor: Int)
    }

    /// Return with `selection` selected (an empty range is the cursor).
    public static func pressReturn(in text: String, selection: Range<Int>) -> ReturnResult {
        let (text, cursor) = removing(selection, from: text)
        let characters = Array(text)
        let lineStart = characters[..<cursor].lastIndex(of: "\n").map { $0 + 1 } ?? 0
        let lineEnd = characters[cursor...].firstIndex(of: "\n") ?? characters.count
        let line = String(characters[lineStart..<lineEnd])
        let marker = listMarker(of: line)
        guard marker != nil || isBareMarker(line) else { return .send }

        if let marker, line.count > marker.text.count {
            // Split at the cursor; the rest of the line goes into the new item.
            let next = marker.next
            let result = String(characters[..<cursor]) + "\n" + next + String(characters[cursor...])
            return .edit(text: result, cursor: cursor + 1 + next.count)
        }
        // An empty item: remove it, which ends the list; the cursor stays on that (now empty) line.
        let result = String(characters[..<lineStart]) + String(characters[lineEnd...])
        return .edit(text: result, cursor: lineStart)
    }

    /// A marker without the space after it (`-`, `1.`): an empty item too.
    private static func isBareMarker(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if ["-", "*", "+", ">"].contains(trimmed) { return true }
        guard let last = trimmed.last, last == "." || last == ")" else { return false }
        let digits = trimmed.dropLast()
        return !digits.isEmpty && digits.count <= 9 && digits.allSatisfy { $0.isASCII && $0.isNumber }
    }

    /// Shift-Return: a plain line break.
    public static func insertNewline(in text: String, selection: Range<Int>) -> (text: String, cursor: Int) {
        let (text, cursor) = removing(selection, from: text)
        let characters = Array(text)
        return (String(characters[..<cursor]) + "\n" + String(characters[cursor...]), cursor + 1)
    }

    // MARK: Private

    private struct Marker {
        /// The marker as written, with indentation and the space after it.
        let text: String
        /// The marker for the next item.
        let next: String
    }

    /// `- `, `* `, `+ `, `1. `, `1) ` or `> ` at the start of the line (indentation kept).
    private static func listMarker(of line: String) -> Marker? {
        let indent = String(line.prefix { $0 == " " || $0 == "\t" })
        let rest = line.dropFirst(indent.count)
        for bullet in ["- ", "* ", "+ ", "> "] where rest.hasPrefix(bullet) {
            return Marker(text: indent + bullet, next: indent + bullet)
        }
        let digits = rest.prefix { $0.isASCII && $0.isNumber }
        guard !digits.isEmpty, digits.count <= 9, let number = Int(digits) else { return nil }
        let after = rest.dropFirst(digits.count)
        for separator in [". ", ") "] where after.hasPrefix(separator) {
            return Marker(text: indent + digits + separator, next: indent + String(number + 1) + separator)
        }
        return nil
    }

    private static func removing(_ selection: Range<Int>, from text: String) -> (String, Int) {
        let characters = Array(text)
        let lower = min(max(selection.lowerBound, 0), characters.count)
        let upper = min(max(selection.upperBound, lower), characters.count)
        return (String(characters[..<lower]) + String(characters[upper...]), lower)
    }
}
