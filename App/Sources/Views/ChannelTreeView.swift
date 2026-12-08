import AppKit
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
        .sheet(item: Binding {
            connection.passwordPrompt.flatMap { connection.model.channels[$0] }
        } set: { connection.passwordPrompt = $0?.id }) { channel in
            ChannelPasswordSheet(channel: channel) { password in
                connection.passwordPrompt = nil
                connection.join(channel.id, password: password)
            } onCancel: {
                connection.passwordPrompt = nil
            }
        }
    }
}

private struct ChannelNode: View {
    let id: ChannelID
    let connection: ConnectionModel
    @Binding var collapsed: Set<ChannelID>
    @State private var rowHeight: CGFloat = 20

    private var dropZone: ChannelDropZone? {
        connection.dropIndicator.flatMap { $0.target == id ? $0.zone : nil }
    }
    @State private var showsDescription = false
    @State private var sheet: ChannelSheet?
    @State private var confirmsDelete = false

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
                    .background(dropZone == .into ? Color.accentColor.opacity(0.25) : .clear, in: .rect(cornerRadius: 5))
                    .overlay(alignment: dropZone == .before ? .top : .bottom) {
                        if dropZone == .before || dropZone == .after {
                            InsertionLine().offset(y: dropZone == .before ? -3 : 3)
                        }
                    }
                    .contentShape(.rect)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { rowHeight = $0 }
                    .onDrop(of: [.plainText], delegate: ChannelDropDelegate(
                        target: channel, connection: connection, rowHeight: rowHeight
                    ))
                    .modifier(ChannelDrag(
                        channel: channel, connection: connection,
                        enabled: id != ServerModel.rootChannelID && connection.can(.write, in: id)
                    ))
                    .onTapGesture(count: 2) { connection.join(id) }
                    .contextMenu { ChannelMenu(channel: channel, connection: connection, sheet: $sheet, confirmsDelete: $confirmsDelete) {
                        showsDescription = true
                    } }
                    .sheet(item: $sheet) { sheet in
                        switch sheet {
                        case .create: ChannelEditorSheet(mode: .create(parent: id), connection: connection)
                        case .edit: ChannelEditorSheet(mode: .edit(channel), connection: connection)
                        case .message: TreeMessageSheet(channel: channel, connection: connection)
                        }
                    }
                    .confirmationDialog("Delete “\(channel.displayName)”?", isPresented: $confirmsDelete) {
                        Button("Delete", role: .destructive) { connection.removeChannel(id) }
                    } message: {
                        Text("Its subchannels are deleted too. Anyone in them moves to the channel above.")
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
            if channel.isEnterRestricted {
                Image(systemName: channel.canEnter ? "lock.open" : "lock.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .help(channel.canEnter ? "Password protected; you have access" : "Password protected")
            }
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

extension Channel {
    var displayName: String { name.isEmpty ? "Root" : name }
    var hasDescription: Bool { !description.isEmpty || descriptionHash != nil }
}

private struct UserRow: View {
    let user: User
    let connection: ConnectionModel
    @State private var showsVolume = false
    @State private var showsComment = false
    @State private var editsComment = false
    @State private var confirmsRegistration = false
    @State private var showsInfo = false
    @State private var sheet: UserSheet?
    @State private var avatarError: String?

    private var isSelf: Bool { user.id == connection.model.ownSession }
    private var isTalking: Bool { connection.talking.contains(user.id) }
    private var local: LocalUserSettings.Entry { connection.localUsers.entry(for: user) }
    private var hasComment: Bool { !user.comment.isEmpty || user.commentHash != nil }

    var body: some View {
        HStack(spacing: 6) {
            // Always the symbol with waves, so the person never shifts; the waves are only
            // visible while talking, and then the whole icon is green. Palette layers: person,
            // then waves.
            if let avatar = connection.avatarImages[user.id] {
                AvatarView(image: avatar, size: 18, isTalking: isTalking)
                    .modifier(AvatarHoverPreview(image: avatar, name: user.name))
                    .frame(width: 22)
                    .accessibilityLabel(isTalking ? "Talking" : "")
            } else {
                Image(systemName: "person.wave.2.fill")
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(
                        isTalking ? Color.green : isSelf ? Color.accentColor : .secondary,
                        isTalking ? Color.green : .clear
                    )
                    .frame(width: 22)
                    .accessibilityLabel(isTalking ? "Talking" : "")
            }
            Text(user.name)
                .fontWeight(isSelf ? .semibold : .regular)
            if let nickname = connection.localUsers.nickname(for: user) {
                NicknameText(nickname)
            }
            Spacer(minLength: 4)
            statusIcons
        }
        .contentShape(.rect)
        .contextMenu {
            UserMenu(
                user: user, connection: connection, isSelf: isSelf, hasComment: hasComment,
                actions: UserMenu.Actions(
                    showVolume: { showsVolume = true }, showComment: { showsComment = true },
                    editComment: { editsComment = true }, register: { confirmsRegistration = true },
                    showInfo: { showsInfo = true }, present: { sheet = $0 }, chooseAvatar: chooseAvatar
                )
            )
        }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .nickname: NicknameSheet(user: user, connection: connection)
            case .kick: ModerationSheet(user: user, isBan: false, connection: connection)
            case .ban: ModerationSheet(user: user, isBan: true, connection: connection)
            }
        }
        .popover(isPresented: $showsInfo, arrowEdge: .trailing) {
            UserInfoView(user: user, connection: connection)
        }
        .alert("Avatar", isPresented: Binding { avatarError != nil } set: { if !$0 { avatarError = nil } }) {
            Button("OK") {}
        } message: {
            Text(avatarError ?? "")
        }
        .confirmationDialog("Register “\(user.name)” on this server?", isPresented: $confirmsRegistration) {
            Button("Register") { connection.registerSelf() }
        } message: {
            Text("""
                The server reserves the name for you and recognises you by your certificate from \
                now on, also for permissions. Keep a backup of this identity (Settings › \
                Identities › Export): without it you can't log in as this user again.
                """)
        }
        .onDrag {
            connection.draggedChannel = nil
            connection.dropIndicator = nil
            return NSItemProvider(object: TreeDrag.payload(for: user) as NSString)
        } preview: {
            Label(user.name, systemImage: "person.fill").padding(4)
        }
        // Dropping onto a user moves into that user's channel.
        .dropDestination(for: String.self) { items, _ in
            let users = items.compactMap(TreeDrag.user(from:))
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

    private func chooseAvatar() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.message = "Choose a picture. Parley crops it to a square and makes it small."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try connection.setOwnAvatar(fromImage: Data(contentsOf: url))
        } catch {
            avatarError = "\(error)"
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
