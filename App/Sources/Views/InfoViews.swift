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
                if let certificate = info.certificate {
                    CertificateRows(certificate: certificate)
                }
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

/// Everything known about a saved server before connecting: its ping answer and its
/// certificate. Shown when resting the mouse on the status in the server list.
struct ServerSummaryView: View {
    let title: String
    let status: ServerStatusMonitor.Status?
    let certificate: ServerCertificateDetails?
    /// What was trusted before, if the certificate replaced it (see `CertificateBadge`).
    var certificateChange: PreviousServerTrust = .none

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 6) {
                InfoSection("Server")
                switch status {
                case .reachable(let result):
                    InfoRow("Version", result.version.description)
                    InfoRow("Users", "\(result.users) of \(result.maxUsers)")
                    InfoRow("Ping", "\(Int((result.latency / .milliseconds(1)).rounded())) ms")
                    InfoRow(
                        "Max voice bandwidth",
                        result.maxBandwidth > 0 ? InfoFormat.bandwidth(UInt32(result.maxBandwidth)) : "Unlimited"
                    )
                case .unreachable:
                    InfoRow("Status", "No answer to ping: the server may be offline, or UDP is blocked on the way.")
                case nil:
                    InfoRow("Status", "Checking…")
                }
                if let certificate {
                    CertificateRows(certificate: certificate, change: certificateChange)
                }
            }
        }
        .padding(16)
        .frame(width: 400, alignment: .leading)
        // A popover inherits the list row's environment: reset font and line limit.
        .font(.body)
        .lineLimit(nil)
        .textSelection(.enabled)
    }
}

/// The server's TLS certificate: who it's for, who issued it, how long it's valid, whether
/// macOS trusts it, and its fingerprint (to compare with what the server admin sees).
private struct CertificateRows: View {
    let certificate: ServerCertificateDetails
    var change: PreviousServerTrust = .none

    var body: some View {
        InfoSection("Certificate")
        InfoRow("Issued to", certificate.subject)
        InfoRow("Valid for", certificate.dnsNames.joined(separator: ", "))
        InfoRow("Issued by", certificate.isSelfSigned ? "Itself (self-signed)" : certificate.issuer)
        if let from = certificate.validFrom, let until = certificate.validUntil {
            GridRow {
                Text("Valid").foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(from.formatted(date: .abbreviated, time: .omitted)) – \(until.formatted(date: .abbreviated, time: .omitted))")
                    if let warning = expiryWarning(until) {
                        Text(warning.text).foregroundStyle(warning.color)
                    }
                }
            }
        }
        InfoRow("Trust", trust)
        if let changeNote {
            GridRow {
                Text("Changed").foregroundStyle(.red).gridColumnAlignment(.trailing)
                Label(changeNote, systemImage: "exclamationmark.shield.fill")
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        GridRow {
            Text("SHA-256").foregroundStyle(.secondary).gridColumnAlignment(.trailing)
            Text(certificate.fingerprint)
                .font(.caption.monospaced())
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 300, alignment: .leading)
        }
    }

    private var changeNote: String? {
        switch change {
        case .none: nil
        case .userTrusted:
            "You trusted a different certificate for this server before. Parley warns before connecting."
        case .systemTrusted:
            "This server had a certificate signed by a trusted authority before. Parley warns before connecting."
        }
    }

    private var trust: String {
        if certificate.isSystemTrusted { return "Trusted by macOS" }
        return certificate.isSelfSigned
            ? "Not checked by an authority: you accepted it"
            : "Not trusted by macOS: you accepted it"
    }

    private func expiryWarning(_ until: Date) -> (text: String, color: Color)? {
        let days = Calendar.current.dateComponents([.day], from: .now, to: until).day ?? 0
        if until < .now { return ("Expired", .red) }
        if days < 14 { return (days <= 1 ? "Expires tomorrow" : "Expires in \(days) days", .orange) }
        return nil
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
