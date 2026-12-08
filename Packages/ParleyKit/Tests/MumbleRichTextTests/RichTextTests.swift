import CoreGraphics
import Foundation
import Testing
@testable import MumbleRichText

struct RichTextTests {
    /// The text of all text blocks, joined by newlines.
    private func text(_ html: String) -> String {
        RichText(html: html).blocks.compactMap { block -> String? in
            if case .text(let string) = block { return String(string.characters) }
            return nil
        }.joined(separator: "\n")
    }

    private func firstText(_ html: String) -> AttributedString? {
        for case .text(let string) in RichText(html: html).blocks { return string }
        return nil
    }

    private func run(_ html: String, containing fragment: String) -> AttributedString.Runs.Run? {
        guard let string = firstText(html) else { return nil }
        return string.runs.first { String(string[$0.range].characters).contains(fragment) }
    }

    // MARK: Text and whitespace

    @Test func collapsesWhitespaceAndDecodesEntities() {
        #expect(text("  Hello \n\t  <b>big</b>   world &amp; &lt;you&gt; &#x1F600; &#65;  ") == "Hello big world & <you> 😀 A")
    }

    @Test func lineBreaksAndBlocks() {
        #expect(text("one<br>two<br><br>three") == "one\ntwo\n\nthree")
        #expect(text("<p>first</p><p>second</p>") == "first\nsecond")
        #expect(text("<div><p>nested</p></div>after") == "nested\nafter")
        // Qt's typical message wrapper.
        let qtMessage = """
            <!DOCTYPE HTML PUBLIC "-//W3C//DTD HTML 4.0//EN"><html><head><meta name="qrichtext" content="1" />\
            <style type="text/css">p, li { white-space: pre-wrap; }</style></head><body style=" font-family:'Sans';">\
            <p style=" margin-top:0px;">Hi there</p></body></html>
            """
        #expect(text(qtMessage) == "Hi there")
    }

    @Test func listsAndTables() {
        #expect(text("<ul><li>a</li><li>b</li></ul>") == "• a\n• b")
        #expect(text("<ol start=3><li>x<li>y</ol>") == "3. x\n4. y")
        #expect(text("<table><tr><th>Name</th><td>Value</td></tr><tr><td>A</td><td>1</td></tr></table>")
            == "Name    Value\nA    1")
    }

    @Test func preformattedKeepsWhitespace() {
        #expect(text("<pre>a  b\n  c</pre>") == "a  b\n  c")
    }

    @Test func toleratesBrokenHTML() {
        #expect(text("<b>unclosed <i>tags") == "unclosed tags")
        #expect(text("stray </b> end and a < sign") == "stray end and a < sign")
        #expect(text("<a href='x'>link</a <<>") == "link")
        #expect(text("<script>alert(1)</script>visible<!-- hidden -->") == "visible")
        #expect(text("") == "")
    }

    // MARK: Formatting

    @Test func inlineStyles() throws {
        let bold = try #require(run("x <b>bold</b>", containing: "bold"))
        #expect(bold.inlinePresentationIntent == .stronglyEmphasized)
        let both = try #require(run("<b><i>both</i></b>", containing: "both"))
        #expect(both.inlinePresentationIntent == [.stronglyEmphasized, .emphasized])
        let css = try #require(run("<span style=\"font-weight:600; font-style:italic\">css</span>", containing: "css"))
        #expect(css.inlinePresentationIntent == [.stronglyEmphasized, .emphasized])
        let plain = try #require(run("<b>b</b> plain", containing: "plain"))
        #expect(plain.inlinePresentationIntent == nil)
    }

    @Test func colours() throws {
        #expect(try #require(CSSColor.components("#ff8000")) == (1, 128.0 / 255, 0))
        #expect(try #require(CSSColor.components("#f00")) == (1, 0, 0))
        #expect(try #require(CSSColor.components("rgb(0, 255, 0)")) == (0, 1, 0))
        #expect(CSSColor.parse("red") != nil)
        #expect(CSSColor.parse("#0000ff") != nil)
        // Default text colours from the sender's theme are dropped.
        #expect(CSSColor.parse("#000000") == nil)
        #expect(CSSColor.parse("white") == nil)
        #expect(CSSColor.parse("nonsense") == nil)
    }

    // MARK: Links

    @Test func linksOnlyForSafeSchemes() throws {
        let safe = try #require(run("<a href=\"https://example.com/x\">site</a>", containing: "site"))
        #expect(safe.link == URL(string: "https://example.com/x"))
        let unsafe = try #require(run("<a href=\"javascript:alert(1)\">bad</a>", containing: "bad"))
        #expect(unsafe.link == nil)
        let file = try #require(run("<a href=\"file:///etc/passwd\">file</a>", containing: "file"))
        #expect(file.link == nil)
    }

    @Test func plainURLsBecomeLinks() throws {
        let link = try #require(run("see https://example.org/page now", containing: "example.org"))
        #expect(link.link == URL(string: "https://example.org/page"))
        #expect(text("see https://example.org/page now") == "see https://example.org/page now")
    }

    // MARK: Images

    /// A 1×1 PNG.
    private let pixel = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="

    @Test func embeddedImagesBecomeImageBlocks() {
        let rich = RichText(html: "before<img src=\"data:image/png;base64,\(pixel)\">after")
        #expect(rich.blocks.count == 3)
        if case .image(let image) = rich.blocks[1] {
            #expect(image.width == 1)
        } else {
            Issue.record("expected an image block")
        }
    }

    @Test func remoteAndBrokenImagesAreNotLoaded() throws {
        let remote = try #require(run("<img src=\"https://tracker.example/p.gif\" alt=\"cat\">", containing: "cat"))
        #expect(remote.link == URL(string: "https://tracker.example/p.gif"))
        #expect(text("<img src=\"https://tracker.example/p.gif\">") == "[Image: tracker.example]")
        #expect(RichText(html: "<img src=\"data:image/png;base64,AAAA\">").isEmpty)
        #expect(RichText(html: "<img src=\"data:text/html;base64,\(pixel)\">").isEmpty)
    }

    // MARK: Sending

    @Test func plainTextToHTML() {
        #expect(RichText.html(fromPlainText: "a < b & c\nnext") == "a &lt; b &amp; c<br>next")
        #expect(RichText.html(fromPlainText: "go to https://example.com/?a=1&b=2 now")
            == "go to <a href=\"https://example.com/?a=1&amp;b=2\">https://example.com/?a=1&amp;b=2</a> now")
        // Round trip through our own reader.
        #expect(text(RichText.html(fromPlainText: "x <y>\nz")) == "x <y>\nz")
    }
}
