import Foundation

/// Converts the HTML Mumble uses for messages and comments to plain text.
///
/// Deliberately not using `NSAttributedString(html:)`: it runs WebKit, can fetch remote
/// resources and is slow. Rich rendering is a later milestone; this is safe and fast.
enum HTMLText {
    static func plainText(_ html: String) -> String {
        var text = html
        for lineBreak in ["<br>", "<br/>", "<br />", "</p>", "</div>", "</li>", "</tr>"] {
            text = text.replacingOccurrences(of: lineBreak, with: "\n", options: .caseInsensitive)
        }
        text = text.replacingOccurrences(of: "<[^>]*>", with: "", options: .regularExpression)
        let entities = ["&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&apos;": "'", "&nbsp;": " "]
        for (entity, character) in entities {
            text = text.replacingOccurrences(of: entity, with: character)
        }
        text = text.replacingOccurrences(of: "&amp;", with: "&") // last, so "&amp;lt;" stays "&lt;"
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
