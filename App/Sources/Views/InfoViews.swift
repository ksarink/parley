import AppKit
import MumbleCore
import MumbleRichText
import SwiftUI

/// Connection details of a user, refreshed while shown.
struct UserInfoView: View {
    let user: User
    let connection: ConnectionModel

    @State private var commentHeight: CGFloat = 0

    private var stats: UserStatistics? { connection.userStatistics[user.id] }
    private var hasComment: Bool { !user.comment.isEmpty || user.commentHash != nil }
    private var friend: LocalUserSettings.Entry { connection.localUsers.entry(for: user) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Avatar, with the name and comment beside it.
            HStack(alignment: .top, spacing: 12) {
                if let avatar = connection.avatarImages[user.id] {
                    AvatarView(image: avatar, size: 72, isTalking: false)
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(user.name).font(.headline)
                        if let nickname = connection.localUsers.nickname(for: user) {
                            NicknameText(nickname)
                        }
                        if friend.isFriend {
                            Image(systemName: "heart.fill").foregroundStyle(.pink).help(FriendText.summary(friend))
                        }
                    }
                    if friend.isFriend, let since = friend.friendSince {
                        Text("Friend since \(since.formatted(date: .abbreviated, time: .omitted))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if friend.isFriend, let note = friend.note {
                        // Only on this Mac.
                        Label(note, systemImage: "note.text")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .help("Your note (only on this Mac)")
                    }
                    if hasComment { comment }
                }
            }
            Divider()
            if let stats {
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 6) {
                    InfoRow("Client", InfoFormat.client(stats))
                    InfoRow("System", [stats.os, stats.osVersion].filter { !$0.isEmpty }.joined(separator: " "))
                    InfoRow("Online for", stats.onlineSeconds.map(InfoFormat.duration))
                    InfoRow("Idle for", stats.idleSeconds.map(InfoFormat.duration))
                    InfoRow("Ping", InfoFormat.pings(stats))
                    InfoRow("Voice bandwidth", stats.bandwidth.map(InfoFormat.bandwidth))
                    InfoRow("Packet loss to server", stats.fromClient.flatMap(InfoFormat.loss))
                    InfoRow("Packet loss from server", stats.fromServer.flatMap(InfoFormat.loss))
                    InfoRow("Address", stats.address)
                    InfoRow("Registered", user.userID == nil ? "No" : "Yes")
                    InfoRow("Certificate", stats.strongCertificate.map { $0 ? "Signed by a trusted authority" : "Self-signed" })
                }
            } else if connection.statisticsDenied.contains(user.id) {
                Text("Connection details aren't available: you may not enter their channel.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .font(.body)
        .lineLimit(nil)
        .padding(16)
        .frame(width: 360, alignment: .leading)
        .onAppear { connection.fetchComment(of: user) }
        .task {
            // Refresh while shown; stop when the server refuses (it would every time).
            connection.statisticsDenied.remove(user.id)
            while !Task.isCancelled, !connection.statisticsDenied.contains(user.id) {
                connection.requestStatistics(of: user.id)
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }
}

extension UserInfoView {
    @ViewBuilder fileprivate var comment: some View {
        if user.hasUnfetchedComment {
            ProgressView().controlSize(.small)
        } else {
            ScrollView {
                RichTextView(rich: RichText(html: user.comment), maxImageWidth: 240)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { commentHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(max(commentHeight, 16), 200))
        }
    }
}

/// The server and our connection to it.
struct ServerInfoView: View {
    let connection: ConnectionModel

    private var info: ServerInfo { connection.serverInfo }
    private var own: UserStatistics? { connection.model.ownSession.flatMap { connection.userStatistics[$0] } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Server Information").font(.headline)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 6) {
                InfoSection("Server")
                InfoRow("Address", "\(connection.address.host):\(connection.address.port)")
                InfoRow("Name", connection.model.channels[ServerModel.rootChannelID]?.name)
                InfoRow("Version", versionText)
                InfoRow("System", info.os)
                InfoRow("Users", usersText)
                InfoRow("Max voice bandwidth", info.maxBandwidth.map(InfoFormat.bandwidth) ?? "Unlimited")
                InfoSection("Connection")
                InfoRow("Encryption", info.tls)
                InfoRow("Voice", connection.voiceRoute == .udp ? "UDP (encrypted)" : "TCP tunnel (UDP unavailable)")
                InfoRow("Ping", own.flatMap(InfoFormat.pings) ?? connection.latency.map { "\(Int($0 / .milliseconds(1))) ms" })
                InfoRow("Packet loss to server", own?.fromClient.flatMap(InfoFormat.loss))
                InfoRow("Packet loss from server", own?.fromServer.flatMap(InfoFormat.loss))
                InfoRow("Connected for", own?.onlineSeconds.map(InfoFormat.duration))
            }
        }
        .padding(20)
        .frame(minWidth: 420)
        .textSelection(.enabled)
        .task {
            while !Task.isCancelled {
                if let own = connection.model.ownSession { connection.requestStatistics(of: own) }
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    private var versionText: String {
        [info.version?.description, info.release].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private var usersText: String {
        let count = connection.model.users.count
        return info.maxUsers.map { "\(count) of \($0)" } ?? "\(count)"
    }
}

private struct InfoRow: View {
    let label: String
    let value: String?

    init(_ label: String, _ value: String?) {
        self.label = label
        self.value = value
    }

    var body: some View {
        if let value, !value.isEmpty {
            GridRow {
                Text(label).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                Text(value).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct InfoSection: View {
    let title: String

    init(_ title: String) {
        self.title = title
    }

    var body: some View {
        GridRow {
            Text(title).font(.subheadline.weight(.semibold)).padding(.top, 4)
            Color.clear.frame(height: 1)
        }
    }
}

enum InfoFormat {
    static func client(_ stats: UserStatistics) -> String {
        [stats.release, stats.version.map { "(protocol \($0))" }].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    static func duration(_ seconds: UInt32) -> String {
        Duration.seconds(Int64(seconds)).formatted(
            .units(allowed: [.days, .hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 2)
        )
    }

    static func pings(_ stats: UserStatistics) -> String? {
        let parts = [
            stats.udpPing.map { "UDP \(Int($0.rounded())) ms" },
            stats.tcpPing.map { "TCP \(Int($0.rounded())) ms" },
        ].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    static func bandwidth(_ bitsPerSecond: UInt32) -> String {
        "\((Double(bitsPerSecond) / 1000).formatted(.number.precision(.fractionLength(0...1)))) kbit/s"
    }

    static func loss(_ packets: UserStatistics.Packets) -> String? {
        packets.lossRate.map {
            "\($0.formatted(.percent.precision(.fractionLength(1)))) (\(packets.lost) lost, \(packets.late) late)"
        }
    }
}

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
    @State private var isHovering = false
    @State private var showsPreview = false

    /// Up to 256 pt for large avatars (sharp on Retina from 512 px); small ones stay at 128 pt so
    /// they don't get blurry.
    private var previewSide: CGFloat {
        let pixels = image.representations.map(\.pixelsWide).max() ?? 0
        return min(256, max(128, CGFloat(pixels) / 2))
    }

    func body(content: Content) -> some View {
        content
            .contentShape(.circle)
            .onHover { hovering in
                isHovering = hovering
                guard hovering else {
                    showsPreview = false
                    return
                }
                Task {
                    try? await Task.sleep(for: .milliseconds(400))
                    if isHovering { showsPreview = true }
                }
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
