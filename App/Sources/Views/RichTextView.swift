import MumbleRichText
import SwiftUI

/// Formatted Mumble text: text blocks with links, and embedded images.
struct RichTextView: View {
    let rich: RichText
    var maxImageWidth: CGFloat = 360

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(rich.blocks.enumerated()), id: \.offset) { _, block in
                switch block {
                case .text(let text):
                    Text(text)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                case .image(let image):
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .frame(maxWidth: min(CGFloat(image.width), maxImageWidth), alignment: .leading)
                        .clipShape(.rect(cornerRadius: 6))
                }
            }
        }
    }
}
