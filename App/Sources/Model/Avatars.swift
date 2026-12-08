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

    func avatar(for identity: UUID?) -> Data? {
        _ = revision
        guard let identity else { return nil }
        return try? Data(contentsOf: fileURL(for: identity))
    }

    func setAvatar(_ data: Data?, for identity: UUID) throws {
        let url = fileURL(for: identity)
        if let data {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } else if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        revision += 1
    }

    private func fileURL(for identity: UUID) -> URL {
        directory.appending(component: "\(identity.uuidString).image")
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
