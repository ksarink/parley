import Testing
@testable import MumbleRichText

struct MarkdownMessageTests {
    @Test func inlineFormatting() {
        #expect(MarkdownMessage.html(from: "**bold** *it* ~~gone~~ `x < y`")
            == "<b>bold</b> <i>it</i> <s>gone</s> <code>x &lt; y</code>")
        #expect(MarkdownMessage.html(from: "[site](https://example.com)") == "<a href=\"https://example.com\">site</a>")
    }

    @Test func plainTextStaysAsItWas() {
        #expect(MarkdownMessage.html(from: "hello\nworld") == "hello<br>world")
        #expect(!MarkdownMessage.hasFormatting("just text, with a https://example.com link"))
        #expect(MarkdownMessage.hasFormatting("**now** formatted"))
        #expect(MarkdownMessage.html(from: "snake_case_name") == "snake_case_name")
    }

    @Test func typedHTMLIsShownNotRun() {
        let html = MarkdownMessage.html(from: "<b>hi</b> & <script>x</script>")
        #expect(!html.contains("<b>"))
        #expect(!html.contains("<script>"))
        #expect(html.contains("&lt;"))
    }

    @Test func unsafeLinksAreNotLinked() {
        #expect(!MarkdownMessage.html(from: "[click](javascript:alert(1))").contains("href"))
    }

    @Test func blocks() {
        #expect(MarkdownMessage.html(from: "- a\n- b") == "<ul><li>a</li><li>b</li></ul>")
        #expect(MarkdownMessage.html(from: "1. a\n2. b") == "<ol><li>a</li><li>b</li></ol>")
        #expect(MarkdownMessage.html(from: "> wise") == "<blockquote><p>wise</p></blockquote>")
        #expect(MarkdownMessage.html(from: "```\nlet a = 1\n```") == "<pre>let a = 1</pre>")
        #expect(MarkdownMessage.html(from: "first\n\nsecond") == "<p>first</p><p>second</p>")
        #expect(MarkdownMessage.html(from: "# Title") == "<h1>Title</h1>")
    }

    @Test func roundTripsThroughTheRenderer() {
        let rich = RichText(html: MarkdownMessage.html(from: "**bold** and *it*"))
        guard case .text(let text) = rich.blocks.first else {
            Issue.record("no text")
            return
        }
        #expect(String(text.characters) == "bold and it")
    }
}
