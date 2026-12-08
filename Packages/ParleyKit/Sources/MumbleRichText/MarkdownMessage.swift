import Foundation

/// Chat messages written in Markdown, as Mumble HTML (like desktop Mumble 1.4+ sends them).
///
/// `**bold**`, `*italic*`, `~~strike~~`, `` `code` ``, `[text](url)`, lists, `> quotes`,
/// code blocks and `#` headings. A single line break stays a line break (it's a chat, not a
/// document); plain URLs become links. HTML typed by the user is shown as text, never run.
public enum MarkdownMessage {
    public static func html(from text: String) -> String {
        let options = AttributedString.MarkdownParsingOptions(
            allowsExtendedAttributes: false, interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible
        )
        guard let parsed = try? AttributedString(markdown: text, options: options) else {
            return RichText.html(fromPlainText: text)
        }
        var writer = Writer(isSingleParagraph: Self.isSingleParagraph(parsed))
        for run in parsed.runs {
            writer.write(
                String(parsed[run.range].characters), blocks: run.presentationIntent,
                inline: run.inlinePresentationIntent ?? [], link: run.link
            )
        }
        return writer.finish()
    }

    /// Whether the text has any Markdown formatting (so a preview is worth showing).
    public static func hasFormatting(_ text: String) -> Bool {
        html(from: text) != RichText.html(fromPlainText: text)
    }

    private static func isSingleParagraph(_ parsed: AttributedString) -> Bool {
        var blocks: Set<Int> = []
        for run in parsed.runs {
            guard let components = run.presentationIntent?.components else { continue }
            guard components.count == 1, case .paragraph = components[0].kind else { return false }
            blocks.insert(components[0].identity)
        }
        return blocks.count <= 1
    }
}

private struct Writer {
    let isSingleParagraph: Bool
    private var html = ""
    /// Open blocks, outermost first.
    private var open: [PresentationIntent.IntentType] = []

    init(isSingleParagraph: Bool) {
        self.isSingleParagraph = isSingleParagraph
    }

    mutating func write(_ text: String, blocks: PresentationIntent?, inline: InlinePresentationIntent, link: URL?) {
        let chain = Array((blocks?.components ?? []).reversed())
        var common = 0
        while common < open.count, common < chain.count, open[common].identity == chain[common].identity {
            common += 1
        }
        while open.count > common { html += closeTag(open.removeLast()) }
        for block in chain[common...] {
            html += openTag(block)
            open.append(block)
        }
        if case .codeBlock = chain.last?.kind {
            html += escape(text.hasSuffix("\n") ? String(text.dropLast()) : text)
            return
        }
        html += inlineHTML(text, inline: inline, link: link)
    }

    mutating func finish() -> String {
        while let block = open.popLast() { html += closeTag(block) }
        return html
    }

    // MARK: Blocks

    private func openTag(_ block: PresentationIntent.IntentType) -> String {
        switch block.kind {
        case .paragraph: paragraphTag(block, closing: false)
        case .header(let level): "<h\(min(max(level, 1), 6))>"
        case .orderedList: "<ol>"
        case .unorderedList: "<ul>"
        case .listItem: "<li>"
        case .blockQuote: "<blockquote>"
        case .codeBlock: "<pre>"
        case .thematicBreak: "<hr>"
        default: ""
        }
    }

    private func closeTag(_ block: PresentationIntent.IntentType) -> String {
        switch block.kind {
        case .paragraph: paragraphTag(block, closing: true)
        case .header(let level): "</h\(min(max(level, 1), 6))>"
        case .orderedList: "</ol>"
        case .unorderedList: "</ul>"
        case .listItem: "</li>"
        case .blockQuote: "</blockquote>"
        case .codeBlock: "</pre>"
        default: ""
        }
    }

    /// A lone paragraph needs no tags; paragraphs in list items neither (tight lists).
    private func paragraphTag(_ block: PresentationIntent.IntentType, closing: Bool) -> String {
        if isSingleParagraph { return "" }
        if let parent = open.last(where: { $0.identity != block.identity }), case .listItem = parent.kind { return "" }
        return closing ? "</p>" : "<p>"
    }

    // MARK: Inline

    private func inlineHTML(_ text: String, inline: InlinePresentationIntent, link: URL?) -> String {
        if inline.contains(.softBreak) || inline.contains(.lineBreak) { return "<br>" }
        var body: String
        if let link, let scheme = link.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) {
            body = "<a href=\"\(escape(link.absoluteString))\">\(escape(text))</a>"
        } else {
            body = RichText.html(fromPlainText: text) // escapes, and links plain URLs
        }
        if inline.contains(.code) { body = "<code>\(body)</code>" }
        if inline.contains(.strikethrough) { body = "<s>\(body)</s>" }
        if inline.contains(.emphasized) { body = "<i>\(body)</i>" }
        if inline.contains(.stronglyEmphasized) { body = "<b>\(body)</b>" }
        return body
    }

    private func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
