import Foundation

/// A server from Mumble's public server list. Its operator chose the name and website.
public struct PublicServer: Sendable, Hashable, Identifiable {
    public var name: String
    public var address: ServerAddress
    /// Only `http` and `https` addresses.
    public var website: URL?
    /// English country name from the list, e.g. "Germany".
    public var country: String
    /// Two upper-case letters, or empty when unknown.
    public var countryCode: String
    /// Two upper-case letters ("EU", "NA", …), or empty when unknown.
    public var continentCode: String

    public var id: ServerAddress { address }
}

/// The public server list run by the Mumble project, as used by desktop Mumble.
public enum PublicServerDirectory {
    public enum Failure: Error {
        case badStatus(Int)
        case tooLarge
        case malformed
    }

    /// The whole list is about 60 kB; far more than that is not the list.
    private static let maxSize = 5_000_000

    /// Downloads the list. It has no user counts or ping times: each server tells those itself
    /// (`ServerPing`).
    public static func fetch(userAgent: String) async throws -> [PublicServer] {
        guard let url = URL(string: "https://publist.mumble.info/v1/list") else { throw Failure.malformed }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        // URLSession accepts gzip by itself. Don't turn that off: without it the service
        // answers 501.
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }

        let (bytes, response) = try await session.bytes(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw Failure.badStatus(status) }
        var data = Data()
        for try await byte in bytes {
            data.append(byte)
            if data.count > maxSize { throw Failure.tooLarge }
        }
        return try parse(data)
    }

    /// Entries without a usable name, host or port are left out, as are repeated addresses.
    static func parse(_ data: Data) throws -> [PublicServer] {
        let collector = Collector()
        let parser = XMLParser(data: data)
        parser.delegate = collector
        guard parser.parse(), collector.isServerList else { throw Failure.malformed }
        return collector.servers
    }

    private final class Collector: NSObject, XMLParserDelegate {
        var servers: [PublicServer] = []
        var isServerList = false
        private var seen: Set<ServerAddress> = []

        func parser(
            _ parser: XMLParser, didStartElement element: String, namespaceURI: String?,
            qualifiedName: String?, attributes: [String: String] = [:]
        ) {
            if element == "servers" { isServerList = true }
            guard element == "server", let server = PublicServer(attributes: attributes),
                  seen.insert(server.address).inserted else { return }
            servers.append(server)
        }
    }
}

extension PublicServer {
    init?(attributes: [String: String]) {
        let name = Self.cleaned(attributes["name"] ?? "")
        let host = (attributes["ip"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !name.isEmpty, !host.isEmpty, host.count <= 253,
              !host.contains(where: { $0.isWhitespace }),
              let port = UInt16(attributes["port"] ?? ""), port > 0 else { return nil }
        self.name = name
        address = ServerAddress(host: host, port: port)
        country = attributes["country"] ?? ""
        countryCode = Self.code(attributes["country_code"])
        continentCode = Self.code(attributes["continent_code"])
        if let url = URL(string: attributes["url"] ?? ""), let scheme = url.scheme?.lowercased(),
           ["http", "https"].contains(scheme), url.host() != nil {
            website = url
        }
    }

    private static func code(_ value: String?) -> String {
        let code = (value ?? "").uppercased()
        return code.count == 2 && code.allSatisfy { ("A"..."Z").contains($0) } ? code : ""
    }

    /// Without control characters and the ones that reverse the text around them.
    private static func cleaned(_ name: String) -> String {
        var scalars = String.UnicodeScalarView()
        scalars.append(contentsOf: name.unicodeScalars.filter {
            $0.properties.generalCategory != .control
                && !(0x202A...0x202E).contains($0.value) && !(0x2066...0x2069).contains($0.value)
        })
        return String(scalars).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
