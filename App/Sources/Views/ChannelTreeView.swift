import AppKit
import MumbleCore
import MumbleRichText
import SwiftUI

/// The channel tree with users, like desktop Mumble: everything expanded by default,
/// double-click (or context menu) to join a channel.
struct ChannelTreeView: View {
    let connection: ConnectionModel
    @State private var collapsed: Set<ChannelID> = []
    /// Briefly marked after "Show Me" or "Show in Channel List".
    @State private var highlighted: SessionID?
    /// What was collapsed before filtering: a filter opens everything so no match hides in a
    /// closed channel, and clearing it brings this back.
    @State private var collapsedBeforeFilter: Set<ChannelID>?

    var body: some View {
        let filter = connection.treeFilter
        let visible = connection.model.visibleTree(filter)
        ScrollViewReader { proxy in
            List {
                if filter.isActive {
                    ChannelFilterBanner(list: connection.channelList, isEmpty: visible.users.isEmpty && visible.channels.count <= 1)
                }
                if connection.model.channels[ServerModel.rootChannelID] != nil {
                    ChannelNode(
                        id: ServerModel.rootChannelID, connection: connection, collapsed: $collapsed,
                        visible: visible, highlighted: highlighted
                    )
                }
            }
            .listStyle(.sidebar)
            .onChange(of: connection.channelList.pendingReveal) { _, reveal in
                if let reveal { show(reveal.user, proxy: proxy) }
            }
            .onAppear {
                if let reveal = connection.channelList.pendingReveal { show(reveal.user, proxy: proxy) }
            }
            .onChange(of: filter.isActive) { _, isActive in
                if isActive {
                    collapsedBeforeFilter = collapsed
                    collapsed = []
                } else if let before = collapsedBeforeFilter {
                    collapsed = before
                    collapsedBeforeFilter = nil
                }
            }
        }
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

    /// Makes `user` visible (clearing a filter that hides them, opening collapsed channels),
    /// scrolls to the middle of the list and marks them for a moment.
    private func show(_ user: SessionID, proxy: ScrollViewProxy) {
        connection.channelList.pendingReveal = nil
        guard let channel = connection.model.users[user]?.channelID else { return }
        if !connection.model.visibleTree(connection.treeFilter).users.contains(user) {
            connection.channelList.clearFilters()
        }
        var next: ChannelID? = channel
        while let id = next {
            collapsed.remove(id)
            next = connection.model.channels[id]?.parentID
        }
        Task {
            // After the list shows the opened channels.
            try? await Task.sleep(for: .milliseconds(50))
            withAnimation { proxy.scrollTo(TreeRowID.user(user), anchor: .center) }
            highlighted = user
            try? await Task.sleep(for: .seconds(1.5))
            withAnimation { if highlighted == user { highlighted = nil } }
        }
    }
}

/// Row ids, to scroll to.
enum TreeRowID: Hashable {
    case user(SessionID)
}

private struct ChannelNode: View {
    let id: ChannelID
    let connection: ConnectionModel
    @Binding var collapsed: Set<ChannelID>
    let visible: VisibleTree
    let highlighted: SessionID?
    @State private var isDropTarget = false
    @State private var showsDescription = false
    @State private var sheet: ChannelSheet?
    @State private var confirmsDelete = false

    var body: some View {
        let model = connection.model
        if let channel = model.channels[id] {
            DisclosureGroup(isExpanded: expanded) {
                ForEach(model.users(in: id).filter { visible.users.contains($0.id) }) { user in
                    UserRow(user: user, connection: connection)
                        .listRowBackground(
                            highlighted == user.id ? RoundedRectangle(cornerRadius: 6).fill(Color.accentColor.opacity(0.25)) : nil
                        )
                        .id(TreeRowID.user(user.id))
                }
                ForEach(model.subchannels(of: id).filter { visible.channels.contains($0.id) }) { child in
                    ChannelNode(
                        id: child.id, connection: connection, collapsed: $collapsed,
                        visible: visible, highlighted: highlighted
                    )
                }
            } label: {
                ChannelRow(channel: channel, isCurrent: model.ownUser?.channelID == id) {
                    connection.fetchDescription(of: channel)
                }
                    .padding(.horizontal, 4)
                    .background(isDropTarget ? Color.accentColor.opacity(0.25) : .clear, in: .rect(cornerRadius: 5))
                    .contentShape(.rect)
                    .dropDestination(for: String.self) { items, _ in
                        let users = items.compactMap(TreeDrag.user(from:))
                        users.forEach { connection.move($0, to: id) }
                        let channels = items.compactMap(TreeDrag.channel(from:))
                        channels.forEach { connection.moveChannel($0, to: id) }
                        return !users.isEmpty || !channels.isEmpty
                    } isTargeted: { isDropTarget = $0 }
                    .modifier(ChannelDrag(channel: channel, enabled: id != ServerModel.rootChannelID && connection.can(.write, in: id)))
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
                    .modifier(AvatarHoverPreview(image: avatar, name: user.name, isEnabled: !showsInfo))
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
        // A double-click opens a private chat (not with ourselves); a click shows who this is:
        // connection details and comment. The double-click goes first, so SwiftUI tells them apart.
        .onTapGesture(count: 2) {
            guard !isSelf else { return }
            showsInfo = false
            connection.openConversation(with: user)
            connection.chatState.focusRequest += 1 // ready to type
        }
        .onTapGesture { showsInfo.toggle() }
        .contextMenu {
            UserMenu(
                user: user, connection: connection, isSelf: isSelf, hasComment: hasComment,
                actions: UserMenu.Actions(
                    showVolume: { showsVolume = true }, showComment: { showsComment = true },
                    editComment: { editsComment = true }, register: { confirmsRegistration = true },
                    present: { sheet = $0 }, chooseAvatar: chooseAvatar
                )
            )
        }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .nickname: NicknameSheet(user: user, connection: connection)
            case .friend: FriendSheet(user: user, connection: connection)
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
        .draggable(TreeDrag.payload(for: user)) {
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
        // Left to right in your chosen order, from Recording to Friend.
        HStack(spacing: 3) {
            if user.isRecording { icon("record.circle", .red, "Recording") }
            if !isSelf, local.isMuted { icon("speaker.slash.circle.fill", .purple, "Muted for you") }
            if user.isPrioritySpeaker { icon("star.fill", .yellow, "Priority speaker") }
            // Each state on its own, like desktop Mumble: an admin's mute/deafen and the user's
            // own can be set at the same time and are lifted separately.
            if user.isSuppressed { icon("mic.slash.fill", .orange, "Suppressed (not allowed to speak here)") }
            if user.isSelfMuted { icon("mic.slash.fill", .secondary, "Muted") }
            if user.isMuted { icon("mic.slash.fill", .red, "Muted by server") }
            if user.isSelfDeafened { icon("speaker.slash.fill", .secondary, "Deafened") }
            if user.isDeafened { icon("speaker.slash.fill", .red, "Deafened by server") }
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
            if !isSelf, local.isFriend {
                icon("heart.fill", .pink, FriendText.summary(local))
            }
        }
        .font(.caption)
    }

    private func icon(_ name: String, _ color: Color, _ help: String) -> some View {
        Image(systemName: name).foregroundStyle(color).help(help)
    }
}
