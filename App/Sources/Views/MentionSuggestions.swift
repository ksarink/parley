import AppKit
import MumbleCore
import SwiftUI

/// The people an "@…" being typed could mean, floating below the message field. Keys are handled by
/// the composer; a click completes too.
struct MentionSuggestions: View {
    let users: [User]
    let highlighted: Int
    let avatars: [SessionID: NSImage]
    let choose: (User) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(users.enumerated()), id: \.element.id) { index, user in
                Button {
                    choose(user)
                } label: {
                    HStack(spacing: 8) {
                        ChatAvatar(image: avatars[user.id], name: user.name, size: 20)
                        Text(user.name).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .foregroundStyle(index == highlighted ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                    .background(index == highlighted ? AnyShapeStyle(.tint) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 5))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
            Text("↑↓ choose · ↩ or ⇥ insert · esc close")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 8)
                .padding(.top, 4)
        }
        .padding(5)
        .frame(width: 240, alignment: .leading)
        .background(.regularMaterial, in: .rect(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.separator) }
        // In a window of its own (FloatingPanel), which draws the shadow.
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Mention suggestions")
    }
}
