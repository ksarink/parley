import AppKit
import MumbleCore
import MumbleRichText
import SwiftUI
import UniformTypeIdentifiers

/// The message input: Markdown with formatting buttons, a live preview, and images (paste,
/// drag in, or pick a file).
struct ChatComposer: View {
    let connection: ConnectionModel
    let placeholder: String
    let isDisabled: Bool
    /// Highlighted "@name" suggestion.
    @State private var suggestionIndex = 0
    /// Where the "@…" starts that Escape closed the suggestions for.
    @State private var dismissedMention: Int?
    @State private var selection: TextSelection?
    @State private var images: [PendingImage] = []
    @State private var keyMonitor: Any?
    @FocusState private var inputFocused: Bool

    /// Kept per conversation, so switching doesn't lose it.
    private var draft: String {
        get { connection.chatState.drafts[connection.selectedConversation] ?? "" }
        nonmutating set { connection.chatState.drafts[connection.selectedConversation] = newValue.isEmpty ? nil : newValue }
    }

    private var draftBinding: Binding<String> { Binding { draft } set: { draft = $0 } }

    /// The "@…" being typed, before Escape is taken into account.
    private var typingRange: Range<Int>? {
        Mentions.typing(in: draft, cursor: selectedOffsets.upperBound)?.range
    }

    /// The "@…" being typed and the people in our channel it could mean.
    private var mention: (range: Range<Int>, users: [User])? {
        guard inputFocused, let typing = Mentions.typing(in: draft, cursor: selectedOffsets.upperBound),
              typing.range.lowerBound != dismissedMention else { return nil }
        let users = connection.mentionableUsers
        let names = Mentions.suggestions(for: typing.typed, among: users.map(\.name)).prefix(6)
        let matching = names.compactMap { name in users.first { $0.name == name } }
        return matching.isEmpty ? nil : (typing.range, matching)
    }

    private var mayUseHTML: Bool { connection.serverInfo.allowsHTML }
    private var canSend: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !images.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if mayUseHTML, MarkdownMessage.hasFormatting(draft) {
                preview
            }
            if !images.isEmpty {
                attachments
            }
            if mayUseHTML {
                formattingBar
            }
            HStack {
                TextField(placeholder, text: draftBinding, selection: $selection, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...8)
                    .focused($inputFocused)
                    .onSubmit(send)
                Button("Emoji", systemImage: "face.smiling", action: showEmojiPicker)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Emoji & Symbols")
                Button("Send", systemImage: "paperplane.fill", action: send)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .disabled(!canSend)
            }
            // Floats below the field (past the window if needed); nothing moves.
            .background {
                FloatingPanel(isShown: mention != nil) {
                    if let mention {
                        MentionSuggestions(users: mention.users, highlighted: min(suggestionIndex, mention.users.count - 1),
                                           avatars: connection.avatarImages) { complete(with: $0) }
                    }
                }
            }
        }
        .padding(10)
        .disabled(isDisabled)
        .onDrop(of: [.image, .fileURL], isTargeted: nil) { providers in
            guard mayUseHTML else { return false }
            providers.forEach(load)
            return true
        }
        .onAppear(perform: installKeyMonitor)
        .onDisappear(perform: removeKeyMonitor)
        .onChange(of: connection.selectedConversation) { inputFocused = true }
        .onChange(of: connection.chatState.focusRequest) {
            inputFocused = true
            selection = TextSelection(insertionPoint: draft.endIndex)
        }
        .onChange(of: mention?.range) { suggestionIndex = 0 }
        // Escape closes the suggestions for one "@…"; any other (or none) brings them back.
        .onChange(of: typingRange) { _, range in
            if range?.lowerBound != dismissedMention { dismissedMention = nil }
        }
    }

    // MARK: Pieces

    private var preview: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Preview").font(.caption2).foregroundStyle(.secondary)
            ScrollView {
                RichTextView(rich: RichText(html: MarkdownMessage.html(from: draft)))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 120)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(8)
        .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 6))
    }

    private var attachments: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(images) { image in
                    Image(nsImage: image.thumbnail)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 56, height: 56)
                        .clipShape(.rect(cornerRadius: 6))
                        .overlay(alignment: .topTrailing) {
                            Button("Remove", systemImage: "xmark.circle.fill") {
                                images.removeAll { $0.id == image.id }
                            }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.plain)
                            .foregroundStyle(.white, .black.opacity(0.6))
                            .padding(2)
                        }
                }
            }
        }
        .scrollIndicators(.never)
    }

    private var formattingBar: some View {
        HStack(spacing: 2) {
            formatButton("Bold", "bold", key: "b") { wrap("**", "**") }
            formatButton("Italic", "italic", key: "i") { wrap("*", "*") }
            formatButton("Strikethrough", "strikethrough", key: "x", modifiers: [.command, .shift]) { wrap("~~", "~~") }
            formatButton("Code", "chevron.left.forwardslash.chevron.right", key: "e") { wrap("`", "`") }
            formatButton("Link", "link", key: "k") { wrap("[", "](https://)", selectingSuffix: "https://") }
            formatButton("Quote", "text.quote", key: nil, help: "Quote (text selected in the chat, or these lines)") {
                // Text selected in the chat becomes the quote; otherwise the lines being typed.
                if let selected = ChatSelection.selectedText() {
                    connection.chatState.insert(ChatState.quote(selected), into: connection.selectedConversation, onNewLine: true)
                } else {
                    prefixLines("> ")
                }
            }
            formatButton("List", "list.bullet", key: nil) { prefixLines("- ") }
            Divider().frame(height: 14).padding(.horizontal, 4)
            Button("Add Image", systemImage: "photo", action: chooseImages)
                .labelStyle(.iconOnly)
                .help("Add images (or paste or drag them in)")
            Spacer()
            Text("Markdown · ⇧↩ new line").font(.caption2).foregroundStyle(.tertiary)
                .help("**bold**, *italic*, ~~strikethrough~~, `code`, [link](https://…), - lists, > quotes. "
                    + "Return sends (in a list: next item); Shift-Return starts a new line.")
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
    }

    private func formatButton(
        _ title: String, _ symbol: String, key: KeyEquivalent?, modifiers: EventModifiers = .command,
        help: String? = nil, action: @escaping () -> Void
    ) -> some View {
        let shortcut = key.map { key in
            let shift = modifiers.contains(.shift) ? "⇧" : ""
            return " (\(shift)⌘\(String(key.character).uppercased()))"
        } ?? ""
        return Button(title, systemImage: symbol, action: action)
            .labelStyle(.iconOnly)
            .help((help ?? title) + shortcut)
            .modifier(OptionalShortcut(key: key, modifiers: modifiers))
    }

    // MARK: Editing

    /// The selected text range, or the cursor; the end of the draft when unknown.
    private var selectedRange: Range<String.Index> {
        if case .selection(let range) = selection?.indices,
           range.lowerBound >= draft.startIndex, range.upperBound <= draft.endIndex {
            return range
        }
        return draft.endIndex..<draft.endIndex
    }

    /// Puts marks around the selection (or the cursor), and selects what's inside.
    private func wrap(_ prefix: String, _ suffix: String, selectingSuffix part: String? = nil) {
        let range = selectedRange
        let selected = String(draft[range])
        let start = draft.distance(from: draft.startIndex, to: range.lowerBound)
        draft.replaceSubrange(range, with: prefix + selected + suffix)
        let insideStart = draft.index(draft.startIndex, offsetBy: start + prefix.count)
        let insideEnd = draft.index(insideStart, offsetBy: selected.count)
        if let part, !selected.isEmpty, let partRange = draft[insideEnd...].range(of: part) {
            selection = TextSelection(range: partRange)
        } else {
            selection = TextSelection(range: insideStart..<insideEnd)
        }
        inputFocused = true
    }

    /// Starts each selected line (or the current one) with `prefix`.
    private func prefixLines(_ prefix: String) {
        let range = selectedRange
        let lineStart = draft[..<range.lowerBound].lastIndex(of: "\n").map { draft.index(after: $0) } ?? draft.startIndex
        let lineEnd = draft[range.upperBound...].firstIndex(of: "\n") ?? draft.endIndex
        let lines = draft[lineStart..<lineEnd].split(separator: "\n", omittingEmptySubsequences: false)
        let replaced = lines.map { prefix + $0 }.joined(separator: "\n")
        let start = draft.distance(from: draft.startIndex, to: lineStart)
        draft.replaceSubrange(lineStart..<lineEnd, with: replaced)
        let end = draft.index(draft.startIndex, offsetBy: start + replaced.count)
        selection = TextSelection(insertionPoint: end)
        inputFocused = true
    }

    private func send() {
        guard canSend else { return }
        if !draft.isEmpty { connection.chatState.lastSent[connection.selectedConversation] = draft }
        connection.sendMessage(draft, images: images.map(\.data))
        draft = ""
        images = []
        inputFocused = true
    }

    /// Opens the system emoji picker. It types into the focused field, so focus the message
    /// field first and open the picker once the focus has moved.
    private func showEmojiPicker() {
        inputFocused = true
        DispatchQueue.main.async {
            NSApp.orderFrontCharacterPalette(nil)
        }
    }

    // MARK: Images

    private func add(_ data: Data) {
        guard let image = NSImage(data: data) else { return }
        images.append(PendingImage(data: data, thumbnail: image))
    }

    private func chooseImages() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            if let data = try? Data(contentsOf: url) { add(data) }
        }
    }

    private func load(_ provider: NSItemProvider) {
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url, let data = try? Data(contentsOf: url), NSImage(data: data) != nil else { return }
                Task { @MainActor in add(data) }
            }
        } else {
            provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                guard let data else { return }
                Task { @MainActor in add(data) }
            }
        }
    }

    /// Keys the text field doesn't do the way a chat should: Return (send, or continue or end
    /// a list), Shift-Return (new line), and ⌘V with an image (attach it; text pastes as usual).
    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if inputFocused, let handled = handleSuggestionKey(event) { return handled ? nil : event }
            if event.keyCode == 36 || event.keyCode == 76 { return handleReturn(event) }
            if event.keyCode == 126, inputFocused, draft.isEmpty, images.isEmpty,
               event.modifierFlags.isDisjoint(with: [.shift, .command, .option, .control]),
               let last = connection.chatState.lastSent[connection.selectedConversation] {
                // ↑ in an empty field: the last message again, to fix or resend.
                setDraft(last, cursor: last.count)
                return nil
            }
            guard event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
                  event.charactersIgnoringModifiers == "v", inputFocused, mayUseHTML else { return event }
            let pasteboard = NSPasteboard.general
            guard pasteboard.string(forType: .string) == nil,
                  let image = NSImage(pasteboard: pasteboard), let data = image.tiffRepresentation else { return event }
            add(data)
            return nil
        }
    }

    /// Keys for the "@name" suggestions while they show: ↑ ↓ choose, Return or Tab complete,
    /// Escape closes. `nil` when they don't show (or for other keys).
    private func handleSuggestionKey(_ event: NSEvent) -> Bool? {
        guard let mention, event.modifierFlags.isDisjoint(with: [.shift, .command, .option, .control]) else { return nil }
        switch event.keyCode {
        case 125: suggestionIndex = min(suggestionIndex + 1, mention.users.count - 1)
        case 126: suggestionIndex = max(suggestionIndex - 1, 0)
        case 36, 76, 48: complete(with: mention.users[min(suggestionIndex, mention.users.count - 1)])
        case 53: dismissedMention = mention.range.lowerBound
        default: return nil
        }
        return true
    }

    private func complete(with user: User) {
        guard let mention else { return }
        let result = Mentions.complete(draft, range: mention.range, with: user.name)
        setDraft(result.text, cursor: result.cursor)
        inputFocused = true
    }

    private func handleReturn(_ event: NSEvent) -> NSEvent? {
        guard inputFocused else { return event }
        // Japanese, Chinese… input: Return confirms the candidate.
        if let editor = NSApp.keyWindow?.firstResponder as? NSTextView, editor.hasMarkedText() { return event }
        let modifiers = event.modifierFlags.intersection([.shift, .command, .option, .control])
        let range = selectedOffsets
        switch modifiers {
        case .shift:
            let result = MarkdownEditing.insertNewline(in: draft, selection: range)
            setDraft(result.text, cursor: result.cursor)
        case []:
            switch MarkdownEditing.pressReturn(in: draft, selection: range) {
            case .send: send()
            case .edit(let text, let cursor): setDraft(text, cursor: cursor)
            }
        default:
            return event
        }
        return nil
    }

    /// The selection as character offsets.
    private var selectedOffsets: Range<Int> {
        let range = selectedRange
        let lower = draft.distance(from: draft.startIndex, to: range.lowerBound)
        return lower..<(lower + draft.distance(from: range.lowerBound, to: range.upperBound))
    }

    private func setDraft(_ text: String, cursor: Int) {
        draft = text
        selection = TextSelection(insertionPoint: text.index(text.startIndex, offsetBy: min(cursor, text.count)))
    }

    private func removeKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }
}

private struct PendingImage: Identifiable {
    let id = UUID()
    let data: Data
    let thumbnail: NSImage
}

private struct OptionalShortcut: ViewModifier {
    let key: KeyEquivalent?
    let modifiers: EventModifiers

    func body(content: Content) -> some View {
        if let key {
            content.keyboardShortcut(key, modifiers: modifiers)
        } else {
            content
        }
    }
}
