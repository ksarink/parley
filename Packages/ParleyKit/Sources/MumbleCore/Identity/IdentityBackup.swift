import Foundation

/// Backups of identities and trusted server certificates: `.p12` files (one per identity), a
/// `Server Certificates.json`, or a zip with several of them.
///
/// Archives are made and unpacked with macOS's `ditto` in a private temporary directory, which
/// is removed again. Reading only takes regular files with a known extension, so links or odd
/// paths inside an archive have no effect.
public enum IdentityBackup {
    public static let certificatesFileName = "Server Certificates.json"

    /// An identity in a backup: its name (the file name) and its `.p12`.
    public struct Identity: Sendable, Equatable {
        public let name: String
        public let pkcs12: Data

        public init(name: String, pkcs12: Data) {
            self.name = name
            self.pkcs12 = pkcs12
        }
    }

    /// What a set of backup files contains.
    public struct Contents: Sendable, Equatable {
        public var identities: [Identity] = []
        public var certificates: [StoredServerCertificate] = []
        /// Files that were skipped, with the reason.
        public var skipped: [String] = []

        public init() {}
    }

    public enum BackupError: Error, CustomStringConvertible, Equatable {
        case archive(String)
        case file(String)

        public var description: String {
            switch self {
            case .archive(let message): "The archive could not be made or read: \(message)"
            case .file(let message): message
            }
        }
    }

    // Limits against huge or malicious files.
    static let maxArchiveSize = 50 << 20
    static let maxFileSize = 2 << 20
    static let maxFiles = 1000

    // MARK: Server certificates file

    private struct CertificatesFile: Codable {
        var format = "parley-server-certificates"
        var version = 1
        var certificates: [CertificateEntry]
    }

    private struct CertificateEntry: Codable {
        var address: String
        var sha256: String
        var kind: String
    }

    public static func encodeCertificates(_ certificates: [StoredServerCertificate]) throws -> Data {
        let file = CertificatesFile(certificates: certificates.map { certificate in
            .init(
                address: certificate.address, sha256: certificate.sha256Fingerprint,
                kind: certificate.kind == .trustedByUser ? "trusted" : "authority"
            )
        })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(file)
    }

    /// The valid entries of a certificates file. Throws if it isn't one.
    public static func decodeCertificates(_ data: Data) throws(BackupError) -> [StoredServerCertificate] {
        guard let file = try? JSONDecoder().decode(CertificatesFile.self, from: data),
              file.format == "parley-server-certificates" else {
            throw .file("This is not a Parley server certificates file.")
        }
        return file.certificates.compactMap { entry in
            let fingerprint = entry.sha256.lowercased()
            guard fingerprint.count == 64, fingerprint.allSatisfy(\.isHexDigit),
                  isAddress(entry.address) else { return nil }
            let kind: StoredServerCertificate.Kind = entry.kind == "authority" ? .signedByAuthority : .trustedByUser
            return StoredServerCertificate(address: entry.address.lowercased(), sha256Fingerprint: fingerprint, kind: kind)
        }
    }

    /// `host:port` with a valid port.
    static func isAddress(_ address: String) -> Bool {
        guard let colon = address.lastIndex(of: ":"), colon != address.startIndex,
              let port = UInt16(address[address.index(after: colon)...]), port > 0 else { return false }
        return !address[..<colon].contains(where: { $0.isWhitespace || $0 == "/" })
    }

    // MARK: Writing

    /// A file name for an identity: no path separators, unique among `taken`.
    static func fileName(for name: String, taken: inout Set<String>) -> String {
        var base = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasPrefix(".") { base.removeFirst() }
        if base.isEmpty { base = "Identity" }
        var candidate = base
        var number = 2
        while taken.contains(candidate.lowercased()) {
            candidate = "\(base) \(number)"
            number += 1
        }
        taken.insert(candidate.lowercased())
        return candidate + ".p12"
    }

    /// Writes a zip with one `.p12` per identity and, if any, the certificates file.
    public static func writeArchive(
        identities: [Identity], certificates: [StoredServerCertificate], to url: URL
    ) throws(BackupError) {
        let folder = try makePrivateDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        do {
            var taken: Set<String> = [certificatesFileName.lowercased()]
            for identity in identities {
                let file = folder.appending(component: fileName(for: identity.name, taken: &taken))
                try identity.pkcs12.write(to: file, options: .withoutOverwriting)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            }
            if !certificates.isEmpty {
                try encodeCertificates(certificates).write(to: folder.appending(component: certificatesFileName))
            }
        } catch {
            throw .file(error.localizedDescription)
        }
        try? FileManager.default.removeItem(at: url)
        // Without --keepParent the files sit at the top of the archive.
        try ditto(["-c", "-k", "--norsrc", folder.path, url.path])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    // MARK: Reading

    /// Reads `.zip`, `.p12`/`.pfx` and certificates `.json` files. Other files are skipped.
    public static func read(_ urls: [URL]) throws(BackupError) -> Contents {
        var contents = Contents()
        for url in urls {
            switch url.pathExtension.lowercased() {
            case "zip":
                let folder = try makePrivateDirectory()
                defer { try? FileManager.default.removeItem(at: folder) }
                guard size(of: url) <= maxArchiveSize else {
                    contents.skipped.append("\(url.lastPathComponent): too large")
                    continue
                }
                try ditto(["-x", "-k", "--norsrc", url.path, folder.path])
                for file in regularFiles(in: folder) { add(file, to: &contents) }
            default:
                add(url, to: &contents)
            }
        }
        return contents
    }

    private static func add(_ file: URL, to contents: inout Contents) {
        let name = file.lastPathComponent
        let kind = file.pathExtension.lowercased()
        guard ["p12", "pfx", "json"].contains(kind) else {
            contents.skipped.append("\(name): not an identity or certificates file")
            return
        }
        guard size(of: file) <= maxFileSize, let data = try? Data(contentsOf: file) else {
            contents.skipped.append("\(name): too large or unreadable")
            return
        }
        if kind == "json" {
            do {
                contents.certificates += try decodeCertificates(data)
            } catch {
                contents.skipped.append("\(name): \(String(describing: error))")
            }
        } else {
            contents.identities.append(Identity(name: file.deletingPathExtension().lastPathComponent, pkcs12: data))
        }
    }

    /// Regular files below `folder` (no links, no hidden or `__MACOSX` entries), at most `maxFiles`.
    private static func regularFiles(in folder: URL) -> [URL] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey]
        guard let walker = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return [] }
        var files: [URL] = []
        for case let url as URL in walker {
            if url.lastPathComponent == "__MACOSX" {
                walker.skipDescendants()
                continue
            }
            let values = try? url.resourceValues(forKeys: Set(keys))
            guard values?.isRegularFile == true, values?.isSymbolicLink != true else { continue }
            files.append(url)
            if files.count >= maxFiles { break }
        }
        return files.sorted { $0.path < $1.path }
    }

    private static func size(of url: URL) -> Int {
        (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? .max
    }

    private static func makePrivateDirectory() throws(BackupError) -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(component: "parley-backup-\(UUID().uuidString)")
        do {
            try FileManager.default.createDirectory(
                at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]
            )
        } catch {
            throw .file(error.localizedDescription)
        }
        return folder
    }

    private static func ditto(_ arguments: [String]) throws(BackupError) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = arguments
        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw .archive(error.localizedDescription)
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let message = String(bytes: errors.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw .archive(message.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }
}
