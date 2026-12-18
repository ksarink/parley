import Foundation
import Testing
@testable import MumbleCore

struct PublicServerDirectoryTests {
    private func parse(_ entries: String) throws -> [PublicServer] {
        try PublicServerDirectory.parse(Data("<?xml version='1.0' standalone='yes'?>\n<servers>\(entries)</servers>".utf8))
    }

    @Test func parsesServer() throws {
        let servers = try parse("""
        <server name="Caf&#233; &amp; Friends" ca="1" continent_code="EU" country="Germany" country_code="de" \
        ip="Voice.Example.com" port="64739" region="Bayern" url="https://example.com/"/>
        """)
        let server = try #require(servers.first)
        #expect(servers.count == 1)
        #expect(server.name == "Café & Friends")
        #expect(server.address == ServerAddress(host: "voice.example.com", port: 64739))
        #expect(server.country == "Germany")
        #expect(server.countryCode == "DE")
        #expect(server.continentCode == "EU")
        #expect(server.website == URL(string: "https://example.com/"))
    }

    @Test func skipsUnusableAndRepeatedEntries() throws {
        let servers = try parse("""
        <server name="" ip="a.example" port="1"/>
        <server name="No host" ip="" port="1"/>
        <server name="Space" ip="a b" port="1"/>
        <server name="Port" ip="a.example" port="65536"/>
        <server name="Zero" ip="a.example" port="0"/>
        <server name="Good" ip="a.example" port="1"/>
        <server name="Same address" ip="A.example" port="1"/>
        <server name="Other port" ip="a.example" port="2"/>
        """)
        #expect(servers.map(\.name) == ["Good", "Other port"])
    }

    @Test(arguments: ["www.example.com", "file:///etc/hosts", "javascript:alert(1)", "https:", ""])
    func keepsOnlyWebAddresses(_ url: String) throws {
        let server = try #require(try parse("<server name=\"A\" ip=\"a.example\" port=\"1\" url=\"\(url)\"/>").first)
        #expect(server.website == nil)
    }

    @Test func cleansNamesButKeepsEmoji() throws {
        let server = try #require(try parse("<server name=\" A&#10;B&#x202E;C 👩‍💻 \" ip=\"a.example\" port=\"1\"/>").first)
        #expect(server.name == "ABC 👩‍💻")
    }

    @Test(arguments: ["", "<html></html>", "<servers><server"])
    func rejectsAnythingElse(_ text: String) {
        #expect(throws: (any Error).self) { try PublicServerDirectory.parse(Data(text.utf8)) }
    }
}
