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

    /// The avatar set in Settings for the identity, if any. This is the only source of our
    /// own avatar: one a server has for us is never taken over.
    func avatar(for identity: UUID?) -> Data? {
        _ = revision
        guard let identity else { return nil }
        return try? Data(contentsOf: imageURL(for: identity))
    }

    /// Sets the identity's avatar, or (nil) removes it.
    func setAvatar(_ data: Data?, for identity: UUID) throws {
        if let data {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: imageURL(for: identity), options: .atomic)
        } else {
            removeFile(imageURL(for: identity))
        }
        removeFile(legacyRemovedURL(for: identity))
        revision += 1
    }

    /// Forgets everything about the identity's avatar (when the identity is deleted).
    func forget(_ identity: UUID) {
        removeFile(imageURL(for: identity))
        removeFile(legacyRemovedURL(for: identity))
        revision += 1
    }

    private func imageURL(for identity: UUID) -> URL {
        directory.appending(component: "\(identity.uuidString).image")
    }

    /// Marker older versions wrote for an avatar removed on purpose; no longer needed, since
    /// having no avatar now always means the server's is removed.
    private func legacyRemovedURL(for identity: UUID) -> URL {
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

    /// Sides of the square avatar in pixels, largest first: sharp in the enlarged hover preview
    /// on Retina screens; smaller ones when the server's size limit needs it. Mumble itself
    /// only limits the file size (`imagemessagelength`, 128 KiB by default), not the pixels.
    static let sides = [512, 384, 256, 128]
    /// Mumble's default `imagemessagelength`, used when the server doesn't say.
    static let defaultLimit = 128 * 1024

    /// The image cropped to a centred square, scaled to the largest of `sides` (never up) that
    /// fits `limit` bytes, as PNG, or JPEG when that is needed to fit.
    static func prepare(_ data: Data, limit: Int?) throws -> Data {
        guard let source = NSImage(data: data), let cgImage = source.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            throw Failure.unreadable
        }
        let limit = (limit ?? 0) > 0 ? limit ?? defaultLimit : defaultLimit
        let crop = min(cgImage.width, cgImage.height)
        let square = cgImage.cropping(to: CGRect(
            x: (cgImage.width - crop) / 2, y: (cgImage.height - crop) / 2, width: crop, height: crop
        )) ?? cgImage
        for side in sides.filter({ $0 <= crop }).nilIfEmpty ?? [crop] {
            guard let bitmap = scaled(square, to: side) else { throw Failure.unreadable }
            if let png = bitmap.representation(using: .png, properties: [:]), png.count <= limit { return png }
            for quality in [0.85, 0.7, 0.5, 0.3] {
                if let jpeg = bitmap.representation(using: .jpeg, properties: [.compressionFactor: quality]),
                   jpeg.count <= limit {
                    return jpeg
                }
            }
        }
        throw Failure.tooLarge
    }

    private static func scaled(_ image: CGImage, to side: Int) -> NSBitmapImageRep? {
        guard let context = CGContext(
            data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        return context.makeImage().map(NSBitmapImageRep.init(cgImage:))
    }

    /// SHA-1, as the server reports an avatar's hash.
    static func hash(_ data: Data) -> Data {
        Data(Insecure.SHA1.hash(data: data))
    }
}

private extension Array {
    var nilIfEmpty: Self? { isEmpty ? nil : self }
}
