import AppKit
import CryptoKit
import Foundation
import Observation

/// Your own avatar per identity, as a file next to the identities. Servers forget the avatar
/// of unregistered users when they disconnect, so Parley sends it again on every connect.
@MainActor @Observable
final class AvatarStore {
    @ObservationIgnored private let directory: URL
    /// Bumped on every change, so views showing an avatar refresh.
    private(set) var revision = 0

    init(directory: URL = URL.applicationSupportDirectory.appending(components: "Parley", "Avatars")) {
        self.directory = directory
    }

    /// What the user chose for an identity's avatar.
    enum Choice: Equatable {
        case image(Data)
        /// Removed on purpose: servers that still have one get it removed.
        case removed
        /// Never chosen in Parley: the identity takes over what a server has.
        case unset
    }

    func choice(for identity: UUID) -> Choice {
        _ = revision
        if let data = try? Data(contentsOf: imageURL(for: identity)) { return .image(data) }
        return FileManager.default.fileExists(atPath: removedURL(for: identity).path) ? .removed : .unset
    }

    func avatar(for identity: UUID?) -> Data? {
        guard let identity, case .image(let data) = choice(for: identity) else { return nil }
        return data
    }

    /// Sets the identity's avatar, or (nil) remembers that it has none.
    func setAvatar(_ data: Data?, for identity: UUID) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let data {
            try data.write(to: imageURL(for: identity), options: .atomic)
            removeFile(removedURL(for: identity))
        } else {
            try Data().write(to: removedURL(for: identity), options: .atomic)
            removeFile(imageURL(for: identity))
        }
        revision += 1
    }

    /// Forgets everything about the identity's avatar (when the identity is deleted).
    func forget(_ identity: UUID) {
        removeFile(imageURL(for: identity))
        removeFile(removedURL(for: identity))
        revision += 1
    }

    private func imageURL(for identity: UUID) -> URL {
        directory.appending(component: "\(identity.uuidString).image")
    }

    private func removedURL(for identity: UUID) -> URL {
        directory.appending(component: "\(identity.uuidString).removed")
    }

    private func removeFile(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }
}

enum AvatarImage {
    enum Failure: Error, CustomStringConvertible {
        case unreadable
        case tooLarge

        var description: String {
            switch self {
            case .unreadable: "The file is not an image Parley can read."
            case .tooLarge: "The image can't be made small enough for this server."
            }
        }
    }

    /// Side of the square avatar in pixels: plenty for the sizes shown, small to send.
    static let side = 128
    /// Mumble's default `imagemessagelength`, used when the server doesn't say.
    static let defaultLimit = 128 * 1024

    /// The image cropped to a centred square, scaled to `side`, as PNG, or JPEG when that is
    /// needed to fit `limit` bytes.
    static func prepare(_ data: Data, limit: Int?) throws -> Data {
        guard let source = NSImage(data: data), let cgImage = source.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            throw Failure.unreadable
        }
        let limit = (limit ?? 0) > 0 ? limit ?? defaultLimit : defaultLimit
        let crop = min(cgImage.width, cgImage.height)
        let square = cgImage.cropping(to: CGRect(
            x: (cgImage.width - crop) / 2, y: (cgImage.height - crop) / 2, width: crop, height: crop
        )) ?? cgImage
        guard let context = CGContext(
            data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { throw Failure.unreadable }
        context.interpolationQuality = .high
        context.draw(square, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let scaled = context.makeImage() else { throw Failure.unreadable }
        let bitmap = NSBitmapImageRep(cgImage: scaled)
        if let png = bitmap.representation(using: .png, properties: [:]), png.count <= limit { return png }
        for quality in [0.85, 0.7, 0.5, 0.3] {
            if let jpeg = bitmap.representation(using: .jpeg, properties: [.compressionFactor: quality]), jpeg.count <= limit {
                return jpeg
            }
        }
        throw Failure.tooLarge
    }

    /// SHA-1, as the server reports an avatar's hash.
    static func hash(_ data: Data) -> Data {
        Data(Insecure.SHA1.hash(data: data))
    }
}
