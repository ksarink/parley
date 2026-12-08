import CoreGraphics
import Foundation
import ImageIO
import SwiftUI

// MARK: - Links

enum Links {
    private static let allowedSchemes: Set<String> = ["http", "https", "mailto"]

    static func allowedURL(_ string: String) -> URL? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
              allowedSchemes.contains(scheme) else { return nil }
        return url
    }

    /// http(s) and mailto links in plain text.
    static func find(in text: String) -> [(Range<String.Index>, URL)] {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return [] }
        let matches = detector.matches(in: text, range: NSRange(text.startIndex..., in: text))
        return matches.compactMap { match in
            guard let url = match.url, let range = Range(match.range, in: text),
                  let scheme = url.scheme?.lowercased(), allowedSchemes.contains(scheme) else { return nil }
            return (range, url)
        }
    }
}

// MARK: - Images

enum EmbeddedImage {
    /// Upper bound for the encoded image; Mumble servers allow far less by default.
    static let maxEncodedLength = 8_000_000
    /// Images are scaled down to this many pixels on the longer side while decoding.
    static let maxPixelSize = 1600

    /// Decodes `data:image/…;base64,…`; anything else (or a broken image) gives nil.
    static func decode(dataURI: String) -> CGImage? {
        let trimmed = dataURI.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count <= maxEncodedLength, trimmed.lowercased().hasPrefix("data:image/"),
              let comma = trimmed.firstIndex(of: ","),
              trimmed[..<comma].lowercased().hasSuffix(";base64"),
              let data = Data(base64Encoded: String(trimmed[trimmed.index(after: comma)...]), options: .ignoreUnknownCharacters),
              let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

// MARK: - Colours

enum CSSColor {
    private static let names: [String: (Double, Double, Double)] = [
        "black": (0, 0, 0), "white": (1, 1, 1), "red": (1, 0, 0), "green": (0, 0.5, 0), "lime": (0, 1, 0),
        "blue": (0, 0, 1), "yellow": (1, 1, 0), "orange": (1, 0.65, 0), "purple": (0.5, 0, 0.5),
        "gray": (0.5, 0.5, 0.5), "grey": (0.5, 0.5, 0.5), "silver": (0.75, 0.75, 0.75), "maroon": (0.5, 0, 0),
        "navy": (0, 0, 0.5), "teal": (0, 0.5, 0.5), "olive": (0.5, 0.5, 0), "fuchsia": (1, 0, 1),
        "magenta": (1, 0, 1), "aqua": (0, 1, 1), "cyan": (0, 1, 1), "brown": (0.65, 0.16, 0.16),
        "pink": (1, 0.75, 0.8), "darkred": (0.55, 0, 0), "darkgreen": (0, 0.39, 0), "darkblue": (0, 0, 0.55),
    ]

    /// A colour that stays readable in light and dark mode, or nil. Near-black and near-white
    /// greys are dropped: they are usually "default text colour" from the sender's theme and
    /// would be invisible on the other theme.
    static func parse(_ value: String) -> Color? {
        guard let (red, green, blue) = components(value.trimmingCharacters(in: .whitespaces).lowercased()) else { return nil }
        let saturation = max(red, green, blue) - min(red, green, blue)
        let luminance = 0.2126 * red + 0.7152 * green + 0.0722 * blue
        if saturation < 0.15, luminance < 0.3 || luminance > 0.8 { return nil }
        return Color(red: red, green: green, blue: blue)
    }

    static func components(_ value: String) -> (Double, Double, Double)? {
        if let named = names[value] { return named }
        if value.hasPrefix("#") {
            var hex = String(value.dropFirst())
            if hex.count == 3 { hex = hex.map { "\($0)\($0)" }.joined() }
            guard hex.count == 6 || hex.count == 8, let number = UInt64(hex.prefix(6), radix: 16) else { return nil }
            return (Double((number >> 16) & 0xFF) / 255, Double((number >> 8) & 0xFF) / 255, Double(number & 0xFF) / 255)
        }
        if value.hasPrefix("rgb") {
            let numbers = value.drop { $0 != "(" }.dropFirst().prefix { $0 != ")" }
                .split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            guard numbers.count >= 3 else { return nil }
            return (min(numbers[0], 255) / 255, min(numbers[1], 255) / 255, min(numbers[2], 255) / 255)
        }
        return nil
    }
}
