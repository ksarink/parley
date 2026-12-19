import AppKit
import SwiftUI

/// A round avatar; a green ring while the user talks.
struct AvatarView: View {
    let image: NSImage
    let size: CGFloat
    let isTalking: Bool

    var body: some View {
        Image(nsImage: image)
            .resizable()
            .interpolation(.high)
            .scaledToFill()
            .frame(width: size, height: size)
            .clipShape(.circle)
            .overlay {
                Circle().strokeBorder(isTalking ? Color.green : Color.secondary.opacity(0.3), lineWidth: isTalking ? 2 : 0.5)
            }
    }
}

/// Shows an avatar larger in a popover while the mouse rests on it (after a short delay, like a
/// tooltip, so moving across the list doesn't flash it).
struct AvatarHoverPreview: ViewModifier {
    let image: NSImage
    let name: String
    /// Off while something else about the user is open (their information), so the two
    /// popovers don't fight.
    var isEnabled = true
    @State private var isHovering = false
    @State private var showsPreview = false

    /// Up to 256 pt for large avatars (sharp on Retina from 512 px); small ones stay at 128 pt so
    /// they don't get blurry.
    static func previewSide(of image: NSImage) -> CGFloat {
        let pixels = image.representations.map(\.pixelsWide).max() ?? 0
        return min(256, max(128, CGFloat(pixels) / 2))
    }

    private var previewSide: CGFloat { Self.previewSide(of: image) }

    func body(content: Content) -> some View {
        content
            .contentShape(.circle)
            .onHover { hovering in
                isHovering = hovering
                guard hovering, isEnabled else {
                    showsPreview = false
                    return
                }
                Task {
                    try? await Task.sleep(for: .milliseconds(400))
                    if isHovering, isEnabled { showsPreview = true }
                }
            }
            .onChange(of: isEnabled) { _, enabled in
                if !enabled { showsPreview = false }
            }
            .popover(isPresented: $showsPreview, arrowEdge: .trailing) {
                VStack(spacing: 8) {
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFill()
                        .frame(width: previewSide, height: previewSide)
                        .clipShape(.rect(cornerRadius: 12))
                    Text(name)
                        .font(.body.weight(.medium))
                        .lineLimit(1)
                }
                .padding(12)
            }
    }
}
