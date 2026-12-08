import CoreGraphics
import Foundation
import ImageIO
import SwiftUI

/// Mumble HTML as displayable pieces: formatted text and embedded images.
///
/// Understands the subset Mumble clients send (Qt rich text): bold, italic, underline,
/// strikethrough, code, headings and font sizes, colours, links, line breaks, paragraphs,
/// lists, tables and embedded (`data:`) images. Nothing is loaded from the network: remote
/// images become links. Links only open for http, https and mailto. Plain URLs in the text
/// become links too.
public struct RichText {
    public enum Block {
        case text(AttributedString)
        case image(CGImage)
    }

    public let blocks: [Block]

    public var isEmpty: Bool { blocks.isEmpty }

    public init(html: String) {
        var builder = Builder()
        for token in HTMLTokenizer.tokenize(html) {
            builder.handle(token)
        }
        blocks = builder.finish()
    }

    /// Plain text typed by the user as Mumble HTML: escaped, line breaks kept, URLs as links
    /// (like desktop Mumble does when sending).
    public static func html(fromPlainText text: String) -> String {
        var html = ""
        var last = text.startIndex
        for (range, url) in Links.find(in: text) {
            html += escape(text[last..<range.lowerBound])
            html += "<a href=\"\(escape(Substring(url.absoluteString)))\">\(escape(text[range]))</a>"
            last = range.upperBound
        }
        html += escape(text[last...])
        return html.replacingOccurrences(of: "\n", with: "<br>")
    }

    private static func escape(_ text: Substring) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}

// MARK: - Builder

private struct Style {
    var bold = 0
    var italic = 0
    var underline = 0
    var strikethrough = 0
    var code = 0
    var preformatted = 0
    var hidden = 0
    var link: URL?
    var color: Color?
    var size: TextSize = .normal
}

private enum TextSize {
    case small, normal, large, larger

    var font: Font? {
        switch self {
        case .small: .caption
        case .normal: nil
        case .large: .headline
        case .larger: .title3
        }
    }
}

private struct Builder {
    private var blocks: [RichText.Block] = []
    private var current = AttributedString()
    private var style = Style()
    /// Open elements with the style that applied before each.
    private var stack: [(name: String, previous: Style)] = []
    private var pendingNewlines = 0
    private var pendingSpace = false
    private var atLineStart = true
    /// Per open list: nil for bullets, else the next number.
    private var lists: [Int?] = []
    private var cellIndex = 0

    private static let voidElements: Set<String> = [
        "br", "img", "hr", "meta", "link", "input", "col", "area", "base", "wbr", "source", "param",
    ]
    private static let hiddenElements: Set<String> = ["script", "style", "head", "title", "template"]
    private static let blockElements: Set<String> = [
        "p", "div", "h1", "h2", "h3", "h4", "h5", "h6", "ul", "ol", "li", "table", "tr", "blockquote",
        "pre", "center", "dl", "dt", "dd", "body", "html", "section", "article", "header", "footer",
    ]

    mutating func handle(_ token: HTMLToken) {
        switch token {
        case .text(let text):
            guard style.hidden == 0 else { return }
            appendText(text)
        case .open(let name, let attributes, let selfClosing):
            open(name, attributes: attributes)
            if selfClosing, !Self.voidElements.contains(name) { close(name) }
        case .close(let name):
            close(name)
        }
    }

    mutating func finish() -> [RichText.Block] {
        flushText()
        return blocks
    }

    // MARK: Elements

    private mutating func open(_ name: String, attributes: [String: String]) {
        if Self.voidElements.contains(name) {
            void(name, attributes: attributes)
            return
        }
        stack.append((name, style))
        if Self.blockElements.contains(name) { lineBreak() }

        switch name {
        case "b", "strong", "th", "dt": style.bold += 1
        case "i", "em", "cite", "var", "dfn": style.italic += 1
        case "u", "ins": style.underline += 1
        case "s", "strike", "del": style.strikethrough += 1
        case "code", "kbd", "samp", "tt": style.code += 1
        case "pre":
            style.preformatted += 1
            style.code += 1
        case "h1", "h2":
            style.size = .larger
            style.bold += 1
        case "h3", "h4", "h5", "h6":
            style.size = .large
            style.bold += 1
        case "small": style.size = .small
        case "big": style.size = .large
        case "blockquote": style.italic += 1
        case "a":
            if let url = attributes["href"].flatMap(Links.allowedURL) { style.link = url }
        case "font":
            if let color = attributes["color"].flatMap(CSSColor.parse) { style.color = color }
            if let size = attributes["size"].flatMap(Self.fontSize) { style.size = size }
        case "ul": lists.append(nil)
        case "ol": lists.append(Int(attributes["start"] ?? "") ?? 1)
        case "li": listItem()
        case "tr": cellIndex = 0
        case "td":
            cell()
        default:
            if Self.hiddenElements.contains(name) { style.hidden += 1 }
        }
        if name == "th" { cell() }
        if let css = attributes["style"] { apply(css: css) }
    }

    private mutating func close(_ name: String) {
        // Unbalanced HTML is common: close up to the matching element, ignore stray ends.
        guard let index = stack.lastIndex(where: { $0.name == name }) else { return }
        style = stack[index].previous
        stack.removeSubrange(index...)
        if name == "ul" || name == "ol" { _ = lists.popLast() }
        if Self.blockElements.contains(name) { lineBreak() }
    }

    private mutating func void(_ name: String, attributes: [String: String]) {
        guard style.hidden == 0 else { return }
        switch name {
        case "br":
            pendingNewlines += 1
            pendingSpace = false
            atLineStart = true
        case "hr":
            lineBreak()
            appendRaw("———", styled: false)
            lineBreak()
        case "img":
            image(source: attributes["src"] ?? "", description: attributes["alt"])
        default:
            break
        }
    }

    private mutating func listItem() {
        let depth = max(0, lists.count - 1)
        let marker: String
        if let number = lists.last ?? nil {
            marker = "\(number). "
            lists[lists.count - 1] = number + 1
        } else {
            marker = "• "
        }
        appendRaw(String(repeating: "    ", count: depth) + marker, styled: false)
    }

    private mutating func cell() {
        if cellIndex > 0 { appendRaw("    ", styled: false) }
        cellIndex += 1
    }

    private mutating func image(source: String, description: String?) {
        if let image = EmbeddedImage.decode(dataURI: source) {
            flushText()
            blocks.append(.image(image))
            return
        }
        // Remote images are never loaded (privacy: the sender would see our IP address).
        if let url = Links.allowedURL(source) {
            let label = description.flatMap { $0.isEmpty ? nil : $0 } ?? url.host() ?? "link"
            let previous = style
            style.link = url
            appendText("[Image: \(label)]")
            style = previous
        }
    }

    // MARK: CSS

    private mutating func apply(css: String) {
        for declaration in css.split(separator: ";") {
            let parts = declaration.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let property = parts[0].trimmingCharacters(in: .whitespaces).lowercased()
            let value = parts[1].trimmingCharacters(in: .whitespaces).lowercased()
            switch property {
            case "font-weight":
                if value == "bold" || value == "bolder" || (Int(value) ?? 0) >= 600 { style.bold += 1 }
            case "font-style":
                if value == "italic" || value == "oblique" { style.italic += 1 }
            case "text-decoration", "text-decoration-line":
                if value.contains("underline") { style.underline += 1 }
                if value.contains("line-through") { style.strikethrough += 1 }
            case "color":
                if let color = CSSColor.parse(value) { style.color = color }
            case "font-size":
                if let size = Self.cssFontSize(value) { style.size = size }
            case "display":
                if value == "none" { style.hidden += 1 }
            default:
                break
            }
        }
    }

    /// `<font size>`: 1…7 (3 is normal) or relative like +1.
    private static func fontSize(_ value: String) -> TextSize? {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        let size: Int
        if trimmed.hasPrefix("+") || trimmed.hasPrefix("-") {
            guard let delta = Int(trimmed) else { return nil }
            size = 3 + delta
        } else {
            guard let absolute = Int(trimmed) else { return nil }
            size = absolute
        }
        switch size {
        case ..<3: return .small
        case 3: return .normal
        case 4: return .large
        default: return .larger
        }
    }

    private static func cssFontSize(_ value: String) -> TextSize? {
        let number = Double(value.prefix { $0.isNumber || $0 == "." }) ?? 0
        guard number > 0 else { return nil }
        let points = value.hasSuffix("px") ? number * 0.75 : number // pt is the default in Qt HTML
        switch points {
        case ..<10: return .small
        case ..<14: return .normal
        case ..<18: return .large
        default: return .larger
        }
    }

    // MARK: Text output

    /// Starts a new line before the next text (block elements). Never more than one.
    private mutating func lineBreak() {
        pendingNewlines = max(pendingNewlines, 1)
        pendingSpace = false
        atLineStart = true
    }

    /// HTML text: whitespace runs collapse to one space, as in a browser.
    private mutating func appendText(_ raw: String) {
        if style.preformatted > 0 {
            appendRaw(raw, styled: true)
            return
        }
        var text = raw.replacingOccurrences(of: "[ \t\n\r\u{0C}]+", with: " ", options: .regularExpression)
        if text.hasPrefix(" ") {
            pendingSpace = true
            text.removeFirst()
        }
        let endsWithSpace = text.hasSuffix(" ")
        if endsWithSpace { text.removeLast() }
        guard !text.isEmpty else { return }
        if pendingSpace, !atLineStart { appendRaw(" ", styled: true) }
        appendRaw(text, styled: true)
        pendingSpace = endsWithSpace
    }

    private mutating func appendRaw(_ text: String, styled: Bool) {
        guard !text.isEmpty else { return }
        if pendingNewlines > 0, !current.characters.isEmpty {
            current.append(AttributedString(String(repeating: "\n", count: min(pendingNewlines, 3))))
        }
        pendingNewlines = 0
        atLineStart = false
        pendingSpace = false
        guard styled else {
            current.append(AttributedString(text))
            return
        }
        if style.link == nil {
            // Plain URLs in the text become links.
            var last = text.startIndex
            for (range, url) in Links.find(in: text) {
                current.append(attributed(String(text[last..<range.lowerBound]), link: nil))
                current.append(attributed(String(text[range]), link: url))
                last = range.upperBound
            }
            current.append(attributed(String(text[last...]), link: nil))
        } else {
            current.append(attributed(text, link: style.link))
        }
    }

    private func attributed(_ text: String, link: URL?) -> AttributedString {
        var result = AttributedString(text)
        guard !text.isEmpty else { return result }
        var intent: InlinePresentationIntent = []
        if style.bold > 0 { intent.insert(.stronglyEmphasized) }
        if style.italic > 0 { intent.insert(.emphasized) }
        if style.strikethrough > 0 { intent.insert(.strikethrough) }
        if style.code > 0 { intent.insert(.code) }
        if !intent.isEmpty { result.inlinePresentationIntent = intent }
        if style.underline > 0 { result.swiftUI.underlineStyle = .single }
        if let color = style.color { result.swiftUI.foregroundColor = color }
        if let font = style.size.font { result.swiftUI.font = font }
        if let link { result.link = link }
        return result
    }

    private mutating func flushText() {
        // Drop trailing line breaks and spaces.
        while let last = current.characters.last, last.isWhitespace {
            current.characters.removeLast()
        }
        if !current.characters.isEmpty { blocks.append(.text(current)) }
        current = AttributedString()
        pendingNewlines = 0
        pendingSpace = false
        atLineStart = true
    }
}
