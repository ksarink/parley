import MumbleCore
import MumbleRichText
import SwiftUI

/// The channel tree with users, like desktop Mumble: everything expanded by default,
/// double-click (or context menu) to join a channel.
struct ChannelTreeView: View {
    let connection: ConnectionModel
    @State private var collapsed: Set<ChannelID> = []

    var body: some View {
        List {
            if connection.model.channels[ServerModel.rootChannelID] != nil {
                ChannelNode(id: ServerModel.rootChannelID, connection: connection, collapsed: $collapsed)
            }
        }
        .listStyle(.sidebar)
    }
}

private struct ChannelNode: View {
    let id: ChannelID
    let connection: ConnectionModel
    @Binding var collapsed: Set<ChannelID>
    @State private var isDropTarget = false
    @State private var showsDescription = false

    var body: some View {
        let model = connection.model
        if let channel = model.channels[id] {
            DisclosureGroup(isExpanded: expanded) {
                ForEach(model.users(in: id)) { user in
                    UserRow(user: user, connection: connection)
                }
                ForEach(model.subchannels(of: id)) { child in
                    ChannelNode(id: child.id, connection: connection, collapsed: $collapsed)
                }
            } label: {
                ChannelRow(channel: channel, isCurrent: model.ownUser?.channelID == id) {
                    connection.fetchDescription(of: channel)
                }
                    .padding(.horizontal, 4)
                    .background(isDropTarget ? Color.accentColor.opacity(0.25) : .clear, in: .rect(cornerRadius: 5))
                    .contentShape(.rect)
                    .dropDestination(for: String.self) { items, _ in
                        let users = items.compactMap(UserDrag.session(from:))
                        users.forEach { connection.move($0, to: id) }
                        return !users.isEmpty
                    } isTargeted: { isDropTarget = $0 }
                    .onTapGesture(count: 2) { connection.join(id) }
                    .contextMenu {
                        Button("Join Channel") { connection.join(id) }
                            .disabled(model.ownUser?.channelID == id)
                        Button("View Description…") { showsDescription = true }
                            .disabled(!channel.hasDescription)
                    }
                    .popover(isPresented: $showsDescription, arrowEdge: .trailing) {
                        CommentView(
                            title: channel.displayName, html: channel.description,
                            isLoading: channel.hasUnfetchedDescription
                        )
                        .onAppear { connection.fetchDescription(of: channel) }
                    }
            }
        }
    }

    private var expanded: Binding<Bool> {
        Binding {
            !collapsed.contains(id)
        } set: { isExpanded in
            if isExpanded { collapsed.remove(id) } else { collapsed.insert(id) }
        }
    }
}

private struct ChannelRow: View {
    let channel: Channel
    let isCurrent: Bool
    let fetchDescription: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Label {
                Text(channel.displayName)
                    .fontWeight(isCurrent ? .semibold : .regular)
            } icon: {
                Image(systemName: channel.links.isEmpty ? "number" : "link")
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            if channel.hasDescription {
                CommentBadge(
                    title: channel.displayName, html: channel.description,
                    isLoading: channel.hasUnfetchedDescription, onShow: fetchDescription
                )
                .font(.caption)
            }
        }
    }
}

private extension Channel {
    var displayName: String { name.isEmpty ? "Root" : name }
    var hasDescription: Bool { !description.isEmpty || descriptionHash != nil }
}

private struct UserRow: View {
    let user: User
    let connection: ConnectionModel
    @State private var showsVolume = false
    @State private var showsComment = false
    @State private var editsComment = false

    private var isSelf: Bool { user.id == connection.model.ownSession }
    private var isTalking: Bool { connection.talking.contains(user.id) }
    private var local: LocalUserSettings.Entry { connection.localUsers.entry(for: user) }
    private var hasComment: Bool { !user.comment.isEmpty || user.commentHash != nil }

    var body: some View {
        HStack(spacing: 6) {
            // Always the symbol with waves, so the person never shifts; the waves are only
            // visible while talking, and then the whole icon is green. Palette layers: person,
            // then waves.
            Image(systemName: "person.wave.2.fill")
                .symbolRenderingMode(.palette)
                .foregroundStyle(
                    isTalking ? Color.green : isSelf ? Color.accentColor : .secondary,
                    isTalking ? Color.green : .clear
                )
                .frame(width: 22)
                .accessibilityLabel(isTalking ? "Talking" : "")
            Text(user.name)
                .fontWeight(isSelf ? .semibold : .regular)
            Spacer(minLength: 4)
            statusIcons
        }
        .contentShape(.rect)
        .contextMenu { menu }
        .draggable(UserDrag.payload(for: user)) {
            Label(user.name, systemImage: "person.fill").padding(4)
        }
        // Dropping onto a user moves into that user's channel.
        .dropDestination(for: String.self) { items, _ in
            let users = items.compactMap(UserDrag.session(from:))
            users.forEach { connection.move($0, to: user.channelID) }
            return !users.isEmpty
        }
        .popover(isPresented: $showsVolume, arrowEdge: .trailing) {
            LocalVolumeView(user: user, connection: connection)
        }
        .popover(isPresented: $editsComment, arrowEdge: .trailing) {
            EditCommentView(user: user, connection: connection) { editsComment = false }
                .onAppear { connection.fetchComment(of: user) }
        }
        .popover(isPresented: $showsComment, arrowEdge: .trailing) {
            CommentView(title: "Comment of \(user.name)", html: user.comment, isLoading: user.hasUnfetchedComment)
                .onAppear { connection.fetchComment(of: user) }
        }
    }

    @ViewBuilder private var menu: some View {
        if !isSelf {
            Button("Volume…") { showsVolume = true }
            Toggle("Mute for Me", isOn: Binding {
                local.isMuted
            } set: { connection.setLocallyMuted($0, for: user) })
            Divider()
        }
        Button("View Comment…") { showsComment = true }
            .disabled(!hasComment)
        if isSelf {
            Button(hasComment ? "Edit Comment…" : "Add Comment…") { editsComment = true }
        }
    }

    @ViewBuilder private var statusIcons: some View {
        HStack(spacing: 3) {
            if user.isRecording { icon("record.circle", .red, "Recording") }
            if user.isPrioritySpeaker { icon("star.fill", .yellow, "Priority speaker") }
            // Each state on its own, like desktop Mumble: an admin's mute/deafen and the user's
            // own can be set at the same time and are lifted separately.
            if user.isMuted { icon("mic.slash.fill", .red, "Muted by server") }
            if user.isSuppressed { icon("mic.slash.fill", .orange, "Suppressed (not allowed to speak here)") }
            if user.isSelfMuted { icon("mic.slash.fill", .secondary, "Muted") }
            if user.isDeafened { icon("speaker.slash.fill", .red, "Deafened by server") }
            if user.isSelfDeafened { icon("speaker.slash.fill", .secondary, "Deafened") }
            if !isSelf, local.isMuted { icon("speaker.slash.circle.fill", .purple, "Muted for you") }
            if !isSelf, !local.isMuted, local.volume != 0 {
                icon(local.volume > 0 ? "speaker.wave.3.fill" : "speaker.wave.1.fill", .secondary,
                     "Volume for you: \(LocalVolumeView.format(local.volume))")
            }
            if hasComment {
                CommentBadge(
                    title: "Comment of \(user.name)", html: user.comment, isLoading: user.hasUnfetchedComment
                ) { connection.fetchComment(of: user) }
            }
            if user.userID != nil { icon("checkmark.seal.fill", .green, "Registered") }
        }
        .font(.caption)
    }

    private func icon(_ name: String, _ color: Color, _ help: String) -> some View {
        Image(systemName: name).foregroundStyle(color).help(help)
    }
}

/// Slider for a user's volume as only we hear it.
private struct LocalVolumeView: View {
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
private struct CommentView: View {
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

/// Drag payload for a user in the tree: plain text with a prefix, so stray text dropped onto
/// a channel is ignored.
private enum UserDrag {
    private static let prefix = "parley-user:"

    static func payload(for user: User) -> String { prefix + String(user.id) }

    static func session(from text: String) -> SessionID? {
        guard text.hasPrefix(prefix) else { return nil }
        return SessionID(text.dropFirst(prefix.count))
    }
}

/// Our own comment as plain text. Formatting set in desktop Mumble becomes plain text.
private struct EditCommentView: View {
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

/// Speech bubble for a user's comment or a channel's description; resting the mouse on it
/// shows the text.
private struct CommentBadge: View {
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
