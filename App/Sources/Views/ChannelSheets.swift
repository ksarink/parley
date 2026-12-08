import MumbleCore
import MumbleRichText
import SwiftUI

/// Creates a channel, or edits one: name, description, password and (new channels) temporary.
struct ChannelEditorSheet: View {
    enum Mode {
        case create(parent: ChannelID)
        case edit(Channel)
    }

    let mode: Mode
    let connection: ConnectionModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var description = ""
    @State private var originalDescription = ""
    @State private var password = ""
    /// The password as loaded; nil while loading or if it couldn't be read.
    @State private var originalPassword: String?
    @State private var passwordState = PasswordState.loading
    @State private var isTemporary = false

    private enum PasswordState { case loading, loaded, unavailable }

    private var isNew: Bool { if case .create = mode { true } else { false } }

    private var parent: ChannelID {
        switch mode {
        case .create(let parent): parent
        case .edit(let channel): channel.parentID ?? ServerModel.rootChannelID
        }
    }

    private var mayMakePermanent: Bool { connection.can(.makeChannel, in: parent) }
    private var mayMakeTemporary: Bool { connection.can(.makeTempChannel, in: parent) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(isNew ? "Add Channel" : "Edit Channel").font(.headline)
            Form {
                TextField("Name", text: $name)
                TextField("Description", text: $description, prompt: Text("Optional"), axis: .vertical)
                    .lineLimit(3...8)
                passwordField
                if isNew {
                    Toggle("Temporary (removed when the last user leaves)", isOn: $isTemporary)
                        .disabled(!(mayMakePermanent && mayMakeTemporary))
                }
            }
            .formStyle(.columns)
            if isNew, isTemporary {
                Text("You'll be moved into the new channel.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(isNew ? "Add" : "Save", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 420)
        .task { await load() }
    }

    @ViewBuilder private var passwordField: some View {
        switch passwordState {
        case .loading:
            LabeledContent("Password") { ProgressView().controlSize(.small) }
        case .loaded:
            TextField("Password", text: $password, prompt: Text("None"))
                .help("Anyone with this password (as an access token) may enter. Empty: no password.")
        case .unavailable:
            LabeledContent("Password") {
                Text("Can't be changed (no permission to edit this channel's access).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func load() async {
        switch mode {
        case .create:
            isTemporary = !mayMakePermanent
            passwordState = .loaded
        case .edit(let channel):
            name = channel.name
            connection.fetchDescription(of: channel)
            // A long description arrives a moment later.
            for _ in 0..<20 where connection.model.channels[channel.id]?.hasUnfetchedDescription == true {
                try? await Task.sleep(for: .milliseconds(100))
            }
            description = RichText(html: connection.model.channels[channel.id]?.description ?? "").plainText
            originalDescription = description
            if let current = await connection.channelPassword(of: channel.id) {
                originalPassword = current
                password = current
                passwordState = .loaded
            } else if !channel.isEnterRestricted || connection.can(.write, in: channel.id) {
                // No password (or one we can't see because the ACL query failed): allow setting one.
                originalPassword = ""
                passwordState = .loaded
            } else {
                passwordState = .unavailable
            }
        }
    }

    private func save() {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPassword = password.trimmingCharacters(in: .whitespacesAndNewlines)
        switch mode {
        case .create(let parent):
            connection.createChannel(
                named: trimmedName, in: parent, description: description, temporary: isTemporary, password: trimmedPassword
            )
        case .edit(let channel):
            connection.editChannel(
                channel.id,
                name: trimmedName == channel.name ? nil : trimmedName,
                description: description == originalDescription ? nil : description,
                password: passwordState == .loaded && trimmedPassword != originalPassword ? trimmedPassword : nil
            )
        }
        dismiss()
    }
}

extension RichText {
    /// The text without formatting (images dropped), for editing as plain text.
    var plainText: String {
        blocks.compactMap { block in
            if case .text(let text) = block { String(text.characters) } else { nil }
        }
        .joined(separator: "\n")
    }
}

/// A message to a channel and all its subchannels.
struct TreeMessageSheet: View {
    let channel: Channel
    let connection: ConnectionModel
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Message to “\(channel.name.isEmpty ? "Root" : channel.name)” and Its Subchannels").font(.headline)
            TextField("Message", text: $text, axis: .vertical)
                .lineLimit(3...8)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Send") {
                    connection.sendTreeMessage(text, to: channel.id)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 400)
    }
}

/// Your own name for someone; only you see it.
struct NicknameSheet: View {
    let user: User
    let connection: ConnectionModel
    @Environment(\.dismiss) private var dismiss
    @State private var nickname = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Nickname for “\(user.name)”").font(.headline)
            Text("Shown next to their name, only on this Mac. It stays when they change their name.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField("Nickname", text: $nickname)
                .onSubmit(save)
            HStack {
                if connection.localUsers.nickname(for: user) != nil {
                    Button("Remove", role: .destructive) {
                        connection.localUsers.setNickname("", for: user)
                        dismiss()
                    }
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save", action: save)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 340)
        .onAppear { nickname = connection.localUsers.nickname(for: user) ?? "" }
    }

    private func save() {
        connection.localUsers.setNickname(nickname, for: user)
        dismiss()
    }
}

/// Adds someone as a friend, with an optional note; or edits the note. Only on this Mac.
struct FriendSheet: View {
    let user: User
    let connection: ConnectionModel
    @Environment(\.dismiss) private var dismiss
    @State private var note = ""

    private var isFriend: Bool { connection.localUsers.entry(for: user).isFriend }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(isFriend ? "Note about “\(user.name)”" : "Add “\(user.name)” as a Friend").font(.headline)
            Text("""
                Friends get a heart in the channel list, on every server. The friend and the note \
                stay on this Mac: nobody else, not even the server, is told.
                """)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField("Note (optional)", text: $note, axis: .vertical)
                .lineLimit(3...8)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(isFriend ? "Save" : "Add Friend", action: save)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 360)
        .onAppear { note = connection.localUsers.entry(for: user).note ?? "" }
    }

    private func save() {
        connection.localUsers.setFriend(true, note: note, for: user)
        dismiss()
    }
}

/// How a friend is described in tooltips: since when, and the note.
enum FriendText {
    static func summary(_ entry: LocalUserSettings.Entry) -> String {
        var text = "Friend"
        if let since = entry.friendSince {
            text += " since \(since.formatted(date: .abbreviated, time: .omitted))"
        }
        if let note = entry.note { text += ": \(note)" }
        return text
    }
}

/// Kick or ban with a reason.
struct ModerationSheet: View {
    let user: User
    let isBan: Bool
    let connection: ConnectionModel
    @Environment(\.dismiss) private var dismiss
    @State private var reason = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(isBan ? "Ban “\(user.name)”" : "Kick “\(user.name)”").font(.headline)
            Text(isBan
                 ? "They are disconnected and can't come back (by certificate and IP address) until an admin lifts the ban."
                 : "They are disconnected but may connect again.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField("Reason", text: $reason, prompt: Text("Optional"))
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(isBan ? "Ban" : "Kick", role: .destructive) {
                    connection.kick(user, reason: reason.trimmingCharacters(in: .whitespacesAndNewlines), ban: isBan)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 360)
    }
}
