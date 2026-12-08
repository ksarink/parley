import AppKit
import Foundation

/// Images in chat messages: scaled down and compressed to fit the server's limit, then
/// embedded in the message as `data:` URIs (as desktop Mumble sends them).
enum ChatImage {
    enum Failure: Error, CustomStringConvertible {
        case unreadable
        case tooLarge

        var description: String {
            switch self {
            case .unreadable: "One of the files is not an image Parley can read."
            case .tooLarge: "The image can't be made small enough for this server's message limit."
            }
        }
    }

    /// Mumble's default `imagemessagelength`, used when the server doesn't say.
    static let defaultLimit = 128 * 1024

    /// Longest side tried first; smaller sizes follow when the image doesn't fit.
    private static let sides: [CGFloat] = [800, 600, 400, 250]

    /// `<img>` tags for the images, sharing what the message may still take after `textBytes`.
    nonisolated static func html(for images: [Data], textBytes: Int, limit: UInt32?) throws -> String {
        guard !images.isEmpty else { return "" }
        let limit = limit.map(Int.init).flatMap { $0 > 0 ? $0 : nil } ?? defaultLimit
        let overhead = 64 // tags and data URI prefix, per image
        let perImage = (limit - textBytes) / images.count - overhead
        // Base64 makes the data a third larger.
        let budget = perImage * 3 / 4
        guard budget > 1000 else { throw Failure.tooLarge }
        return try images.map { image in
            let (data, type) = try compress(image, maxBytes: budget)
            return "<img src=\"data:\(type);base64,\(data.base64EncodedString())\" />"
        }
        .joined(separator: "<br>")
    }

    /// PNG when that fits (sharp screenshots), else JPEG at decreasing quality and size.
    nonisolated static func compress(_ data: Data, maxBytes: Int) throws -> (Data, String) {
        guard let source = NSBitmapImageRep(data: data)?.cgImage ?? NSImage(data: data)?.cgImage(
            forProposedRect: nil, context: nil, hints: nil
        ) else { throw Failure.unreadable }
        let longest = CGFloat(max(source.width, source.height))
        for side in sides where side <= longest || side == sides[0] {
            let bitmap = scaled(source, longest: min(side, longest))
            if let png = bitmap.representation(using: .png, properties: [:]), png.count <= maxBytes {
                return (png, "image/png")
            }
            for quality in [0.8, 0.6, 0.4] {
                if let jpeg = bitmap.representation(using: .jpeg, properties: [.compressionFactor: quality]),
                   jpeg.count <= maxBytes {
                    return (jpeg, "image/jpeg")
                }
            }
        }
        throw Failure.tooLarge
    }

    private nonisolated static func scaled(_ image: CGImage, longest: CGFloat) -> NSBitmapImageRep {
        let scale = longest / CGFloat(max(image.width, image.height))
        let width = max(1, Int((CGFloat(image.width) * scale).rounded()))
        let height = max(1, Int((CGFloat(image.height) * scale).rounded()))
        guard scale < 1, let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return NSBitmapImageRep(cgImage: image) }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return NSBitmapImageRep(cgImage: context.makeImage() ?? image)
    }
}
