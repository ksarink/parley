import MumbleCore
import SwiftUI

struct ServerView: View {
    let connection: ConnectionModel

    var body: some View {
        NavigationSplitView {
            ChannelTreeView(connection: connection)
                .navigationSplitViewColumnWidth(min: 220, ideal: 280)
        } detail: {
            ChatView(connection: connection)
        }
        .navigationTitle(connection.model.channels[ServerModel.rootChannelID]?.name ?? connection.address.host)
        .navigationSubtitle(subtitle)
        .toolbar { toolbar }
        .overlay {
            if connection.state != .connected {
                ProgressView("Connecting to \(connection.address.host)…")
                    .padding(24)
                    .background(.regularMaterial, in: .rect(cornerRadius: 12))
            }
        }
        .alert("Not Allowed", isPresented: noticeBinding) {
            Button("OK") { connection.notice = nil }
        } message: {
            Text(connection.notice ?? "")
        }
    }

    private var subtitle: String {
        var parts = [connection.address.host]
        if let version = connection.serverInfo.version { parts.append(version.description) }
        if let latency = connection.latency {
            parts.append("\(Int(latency / .milliseconds(1))) ms")
        }
        return parts.joined(separator: " · ")
    }

    private var noticeBinding: Binding<Bool> {
        Binding { connection.notice != nil } set: { if !$0 { connection.notice = nil } }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup {
            let own = connection.ownUser
            Toggle(isOn: Binding(get: { own?.isSelfMuted ?? false }, set: { _ in connection.toggleSelfMute() })) {
                Label("Mute", systemImage: own?.isSelfMuted == true ? "mic.slash.fill" : "mic.fill")
            }
            .help("Mute your microphone")
            Toggle(isOn: Binding(get: { own?.isSelfDeafened ?? false }, set: { _ in connection.toggleSelfDeafen() })) {
                Label("Deafen", systemImage: own?.isSelfDeafened == true ? "speaker.slash.fill" : "speaker.wave.2.fill")
            }
            .help("Stop hearing others (also mutes)")
            Button {
                connection.disconnect()
            } label: {
                Label("Disconnect", systemImage: "phone.down.fill")
            }
            .help("Disconnect")
        }
    }
}
