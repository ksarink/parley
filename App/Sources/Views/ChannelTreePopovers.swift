import MumbleCore
import MumbleRichText
import SwiftUI

/// Asks for the password of a locked channel; it is kept as an access token for this server.
struct ChannelPasswordSheet: View {
    let channel: Channel
    let onJoin: (String) -> Void
    let onCancel: () -> Void
    @State private var password = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("“\(channel.name)” Needs a Password", systemImage: "lock.fill").font(.headline)
            Text("Parley remembers it for this server (see Access Tokens in the toolbar).")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            SecureField("Password", text: $password)
                .onSubmit { if !password.isEmpty { onJoin(password) } }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Join") { onJoin(password) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(password.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 340)
    }
}

/// Slider for a user's volume as only we hear it.
struct LocalVolumeView: View {
    let user: User
    let connection: ConnectionModel

    static func format(_ volume: Double) -> String {
        volume == 0 ? "unchanged" : String(format: "%+.0f dB", volume)
    }

    var body: some View {
        let volume = connection.localUsers.entry(for: user).volume
        VStack(alignment: .leading, spacing: 8) {
            Text("Volume of \(user.name)").font(.headline)
            Text("Only changes what you hear.").font(.caption).foregroundStyle(.secondary)
            HStack {
                Image(systemName: "speaker.fill").foregroundStyle(.secondary)
                Slider(
                    value: Binding { volume } set: { connection.setLocalVolume($0.rounded(), for: user) },
                    in: LocalUserSettings.volumeRange
                )
                .accessibilityLabel("Volume")
                .accessibilityValue(Self.format(volume))
                Image(systemName: "speaker.wave.3.fill").foregroundStyle(.secondary)
            }
            HStack {
                Text(Self.format(volume)).monospacedDigit().foregroundStyle(.secondary)
                Spacer()
                Button("Reset") { connection.setLocalVolume(0, for: user) }
                    .disabled(volume == 0)
            }
        }
        .padding()
        .frame(width: 280)
    }
}

/// A comment or channel description as plain text, with a spinner while it is fetched.
struct CommentView: View {
    let title: String
    let isLoading: Bool
    private let rich: RichText
    /// Measured height of the whole text.
    @State private var textHeight: CGFloat = 0

    private static let maxTextHeight: CGFloat = 300

    init(title: String, html: String, isLoading: Bool) {
        self.title = title
        self.isLoading = isLoading
        rich = RichText(html: html)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            if isLoading {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity)
            } else {
                // The popover takes the text's real height (measured, so it also grows when the
                // text arrives after a fetch); beyond the maximum it scrolls.
                ScrollView {
                    RichTextView(rich: rich, maxImageWidth: 288)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { textHeight = $0 }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: min(max(textHeight, 16), Self.maxTextHeight))
            }
        }
        .padding()
        .frame(width: 320)
        // A popover inherits the environment of where it's attached: list rows limit text to
        // one line, and the badges use a small font. Reset both so it looks the same everywhere.
        .font(.body)
        .lineLimit(nil)
    }
}

/// Speech bubble for a user's comment or a channel's description; resting the mouse on it
/// shows the text.
struct CommentBadge: View {
    let title: String
    let html: String
    let isLoading: Bool
    /// Called when the popover opens (to fetch the text if needed).
    let onShow: () -> Void
    @State private var isHovering = false
    @State private var showsText = false

    var body: some View {
        Image(systemName: "text.bubble")
            .foregroundStyle(.secondary)
            .contentShape(.rect)
            .onHover { hovering in
                isHovering = hovering
                guard hovering else {
                    showsText = false
                    return
                }
                // A short delay, like a tooltip, so moving the mouse across doesn't flash it.
                Task {
                    try? await Task.sleep(for: .milliseconds(400))
                    if isHovering { showsText = true }
                }
            }
            .popover(isPresented: $showsText, arrowEdge: .trailing) {
                CommentView(title: title, html: html, isLoading: isLoading)
                    .onAppear(perform: onShow)
            }
            .accessibilityLabel(title)
    }
}

/// Our own comment as plain text. Formatting set in desktop Mumble becomes plain text.
struct EditCommentView: View {
    let user: User
    let connection: ConnectionModel
    let onDone: () -> Void
    @State private var text = ""
    @State private var loaded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Your Comment").font(.headline)
            Text("Everyone on the server can read it.").font(.caption).foregroundStyle(.secondary)
            if user.hasUnfetchedComment && !loaded {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 120)
            } else {
                TextEditor(text: $text)
                    .font(.body)
                    .frame(height: 120)
                    .scrollContentBackground(.hidden)
                    .padding(4)
                    .background(.background, in: .rect(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
            }
            HStack {
                if !user.comment.isEmpty || user.commentHash != nil {
                    Button("Remove", role: .destructive) {
                        connection.setOwnComment("")
                        onDone()
                    }
                }
                Spacer()
                Button("Cancel", role: .cancel, action: onDone)
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    connection.setOwnComment(text)
                    onDone()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(user.hasUnfetchedComment && !loaded)
            }
        }
        .padding()
        .frame(width: 340)
        .onAppear(perform: load)
        .onChange(of: user.comment) { load() }
    }

    /// Fills the editor once the text is known (it may still be fetched from the server).
    private func load() {
        guard !loaded, !user.hasUnfetchedComment else { return }
        text = HTMLText.plainText(user.comment)
        loaded = true
    }
}
