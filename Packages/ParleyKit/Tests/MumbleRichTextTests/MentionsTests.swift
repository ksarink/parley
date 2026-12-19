import MumbleRichText
import Testing

struct MentionsTests {
    @Test func findsTheMentionBeingTyped() throws {
        let found = try #require(Mentions.typing(in: "hi @ke", cursor: 6))
        #expect(found.range == 3..<6)
        #expect(found.typed == "ke")
        #expect(Mentions.typing(in: "@", cursor: 1)?.typed == "")
        // Cursor in the middle: only what is before it counts.
        #expect(Mentions.typing(in: "@kelvin", cursor: 3)?.typed == "ke")
    }

    @Test func ignoresAddressesAndFinishedWords() {
        #expect(Mentions.typing(in: "mail me@home", cursor: 12) == nil)
        #expect(Mentions.typing(in: "@kelvin hi", cursor: 10) == nil)
        #expect(Mentions.typing(in: "no at here", cursor: 5) == nil)
        #expect(Mentions.typing(in: "", cursor: 0) == nil)
    }

    @Test func suggestsStartingNamesFirst() {
        let names = ["Mike", "anna", "Hanna", "Bob"]
        #expect(Mentions.suggestions(for: "an", among: names) == ["anna", "Hanna"])
        #expect(Mentions.suggestions(for: "", among: names) == ["anna", "Bob", "Hanna", "Mike"])
        #expect(Mentions.suggestions(for: "zz", among: names).isEmpty)
    }

    @Test func completesWithTheName() {
        let result = Mentions.complete("hi @ke", range: 3..<6, with: "Kelvin")
        #expect(result.text == "hi @Kelvin ")
        #expect(result.cursor == 11)
        let middle = Mentions.complete("@ke how are you", range: 0..<3, with: "Kelvin")
        #expect(middle.text == "@Kelvin how are you")
        #expect(middle.cursor == 8)
    }

    @Test func findsOurNameAsAWord() {
        #expect(Mentions.mention(of: "Kelvin", in: "hey @kelvin, look"))
        #expect(Mentions.mention(of: "Kelvin", in: "Kelvin!"))
        #expect(!Mentions.mention(of: "Kelvin", in: "the Kelvins are here"))
        #expect(!Mentions.mention(of: "Kel", in: "Kelvin"))
        #expect(!Mentions.mention(of: "", in: "anything"))
    }
}
