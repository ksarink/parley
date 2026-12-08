import Testing
@testable import MumbleRichText

struct MarkdownEditingTests {
    private func press(_ text: String, at cursor: Int? = nil) -> MarkdownEditing.ReturnResult {
        let position = cursor ?? text.count
        return MarkdownEditing.pressReturn(in: text, selection: position..<position)
    }

    @Test func plainTextSends() {
        #expect(press("hello") == .send)
        #expect(press("") == .send)
        #expect(press("- a\nafter the list") == .send)
    }

    @Test func continuesLists() {
        #expect(press("- milk") == .edit(text: "- milk\n- ", cursor: 9))
        #expect(press("* a") == .edit(text: "* a\n* ", cursor: 6))
        #expect(press("1. one") == .edit(text: "1. one\n2. ", cursor: 10))
        #expect(press("9) nine") == .edit(text: "9) nine\n10) ", cursor: 12))
        #expect(press("> wise") == .edit(text: "> wise\n> ", cursor: 9))
        #expect(press("  - nested") == .edit(text: "  - nested\n  - ", cursor: 15))
    }

    @Test func emptyItemEndsTheList() {
        #expect(press("- milk\n- ") == .edit(text: "- milk\n", cursor: 7))
        #expect(press("- milk\n-") == .edit(text: "- milk\n", cursor: 7))
        #expect(press("1. a\n2. ") == .edit(text: "1. a\n", cursor: 5))
        // …and then Return sends.
        #expect(press("- milk\n") == .send)
    }

    @Test func splitsAnItemAtTheCursor() {
        #expect(press("- milkbread", at: 6) == .edit(text: "- milk\n- bread", cursor: 9))
    }

    @Test func shiftReturnIsAPlainLineBreak() {
        let result = MarkdownEditing.insertNewline(in: "- a", selection: 3..<3)
        #expect(result.text == "- a\n")
        #expect(result.cursor == 4)
        let replaced = MarkdownEditing.insertNewline(in: "abcdef", selection: 2..<4)
        #expect(replaced.text == "ab\nef")
        #expect(replaced.cursor == 3)
    }

    @Test func numbersAloneAreNotLists() {
        #expect(press("2024 was a year") == .send)
        #expect(press("3.14") == .send)
    }
}
