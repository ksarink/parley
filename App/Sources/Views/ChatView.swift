import MumbleCore
import MumbleRichText
import SwiftUI

/// Welcome text plus the chat of the current session.
struct ChatView: View {
    let connection: ConnectionModel
    /// The newest messages are in view; new ones then scroll in by themselves.
    @State private var isAtBottom = true
    /// Messages that arrived while scrolled up.
    @State private var missed = 0
    @FocusState private var searchFocused: Bool
    /// The "New messages" line is on screen.
    @State private var markerVisible = false
    /// `.key` while the window is in front.
    @Environment(\.controlActiveState) private var activeState

    private var state: ChatState { connection.chatState }

    /// The lines of the shown conversation; while searching, only the messages that match.
    private var items: [ChatItem] {
        let shown = connection.selectedConversation
        let items = connection.chat.filter { connection.conversation(of: $0) == shown }
        guard let query = state.search?.trimmingCharacters(in: .whitespaces), !query.isEmpty else { return items }
        return items.filter { item in
            guard case .message(let message, _) = item else { return false }
            return message.senderName.localizedCaseInsensitiveContains(query)
                || HTMLText.plainText(message.html).localizedCaseInsensitiveContains(query)
        }
    }

    private var partnerIsGone: Bool {
        if case .user(let partner) = connection.selectedConversation { return connection.model.users[partner] == nil }
        return false
    }

    var body: some View {
        VStack(spacing: 0) {
            if !connection.privateConversations.isEmpty {
                ConversationBar(connection: connection)
                Divider()
            }
            if state.search != nil {
                searchBar
                Divider()
            }
            ScrollViewReader { proxy in
                messages(proxy)
            }

            Divider()
            ChatComposer(connection: connection, placeholder: placeholder, isDisabled: partnerIsGone)
        }
        .disabled(connection.state != .connected)
        .background {
            // ⌘F, while the chat is shown.
            Button("Find") { openSearch() }
                .keyboardShortcut("f")
                .opacity(0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    // MARK: Messages

    private func messages(_ proxy: ScrollViewProxy) -> some View {
        let items = items
        let marker = state.search == nil ? state.firstUnread[connection.selectedConversation] : nil
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if connection.selectedConversation == .channel, state.search == nil, !connection.welcome.isEmpty {
                    RichTextView(rich: connection.welcome)
                        .foregroundStyle(.secondary)
                        .padding(.bottom, 6)
                }
                ForEach(ChatLine.lines(items)) { line in
                    if line.startsDay {
                        ChatSeparator.day(line.item.date).padding(.top, 10)
                    }
                    if line.id == marker {
                        ChatSeparator(title: "New messages", isNew: true)
                            .padding(.top, 10)
                            .id(Self.markerID)
                            .onScrollVisibilityChange(threshold: 0.9) { markerVisible = $0 }
                            .onDisappear { markerVisible = false }
                    }
                    Group {
                        switch line.item {
                        case .message(let message, let rich):
                            MessageRow(message: message, rich: rich, showsHeader: line.startsGroup || line.id == marker,
                                       connection: connection)
                        case .event(let event): EventRow(event: event)
                        }
                    }
                    // Messages of one group sit close together.
                    .padding(.top, line.startsGroup ? 10 : 2)
                    .id(line.id)
                }
                if state.search != nil, items.isEmpty {
                    Text("No messages found").foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.top, 20)
                }
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
            // The very end, below the padding: scrolling to the last message would stop short.
            Color.clear.frame(height: 0).id(Self.bottomID)
        }
        // Messages end below the top bar instead of scrolling under it: from macOS 26
        // the bar is see-through, and the blur over the messages goes away while the
        // window isn't key (e.g. with the server information open).
        .clipped()
        .onScrollGeometryChange(for: Bool.self) { geometry in
            // The visible rect, not offset + container height: the scroll view reaches under the
            // top bar, and that inset would never count as scrolled down.
            geometry.visibleRect.maxY >= geometry.contentSize.height - 40
        } action: { _, atBottom in
            isAtBottom = atBottom
            if atBottom { missed = 0 }
        }
        .overlay(alignment: .bottomTrailing) {
            if !isAtBottom {
                jumpButton(proxy)
            }
        }
        .onChange(of: items.last?.id) { _, id in
            guard let id else { return }
            // Follow new messages only when already at the end (or when we sent it), so
            // reading further up isn't interrupted.
            if isAtBottom || isOwn(items.last) {
                // Seen as it arrives: no "New messages" line for it.
                if activeState == .key, state.firstUnread[connection.selectedConversation] == id {
                    state.firstUnread[connection.selectedConversation] = nil
                }
                withAnimation { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
            } else if state.search == nil {
                missed += 1
            }
        }
        .onChange(of: connection.selectedConversation) { left, _ in
            state.firstUnread[left] = nil // read now
            showStart(proxy)
        }
        .onAppear { showStart(proxy) }
        // Seen: once the line has been on screen a few seconds with the window in front, the
        // messages count as read and it goes away.
        .task(id: MarkerWatch(marker: marker, isVisible: markerVisible, isKey: activeState == .key)) {
            guard let marker, markerVisible, activeState == .key else { return }
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, state.firstUnread[connection.selectedConversation] == marker else { return }
            withAnimation { state.firstUnread[connection.selectedConversation] = nil }
        }
    }

    /// The first unread message if there is one, otherwise the newest.
    private func showStart(_ proxy: ScrollViewProxy) {
        missed = 0
        if state.firstUnread[connection.selectedConversation] != nil {
            proxy.scrollTo(Self.markerID, anchor: .top)
        } else {
            proxy.scrollTo(Self.bottomID, anchor: .bottom)
        }
    }

    private func jumpButton(_ proxy: ScrollViewProxy) -> some View {
        Button {
            withAnimation { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
        } label: {
            Label(missed > 0 ? "\(missed) new" : "Latest", systemImage: "arrow.down")
                .font(.callout.weight(.medium))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
        }
        .buttonStyle(.plain)
        .foregroundStyle(missed > 0 ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
        .background(missed > 0 ? AnyShapeStyle(.tint) : AnyShapeStyle(.regularMaterial), in: .capsule)
        .shadow(color: .black.opacity(0.15), radius: 3, y: 1)
        .padding(12)
        .help("Jump to the newest message")
    }

    private func isOwn(_ item: ChatItem?) -> Bool {
        guard case .message(let message, _) = item else { return false }
        return message.sender != nil && message.sender == connection.model.ownSession
    }

    private static let markerID = "new-messages"
    private static let bottomID = "bottom"

    private struct MarkerWatch: Equatable {
        let marker: UUID?
        let isVisible: Bool
        let isKey: Bool
    }

    // MARK: Search

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search messages", text: Binding { state.search ?? "" } set: { state.search = $0 })
                .textFieldStyle(.plain)
                .focused($searchFocused)
                .onExitCommand { state.search = nil }
            if let query = state.search, !query.trimmingCharacters(in: .whitespaces).isEmpty {
                Text(items.count == 1 ? "1 message" : "\(items.count) messages")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Button("Done") { state.search = nil }
                .buttonStyle(.borderless)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func openSearch() {
        if state.search == nil { state.search = "" }
        searchFocused = true
    }

    private var placeholder: String {
        if case .user(let partner) = connection.selectedConversation {
            let name = connection.conversationName(partner)
            return partnerIsGone ? "\(name) has left the server" : "Private message to \(name)"
        }
        guard let channelID = connection.ownUser?.channelID,
              let channel = connection.model.channels[channelID] else { return "Message" }
        return "Message #\(channel.name.isEmpty ? "Root" : channel.name)"
    }
}
