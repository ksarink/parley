import MumbleCore
import SwiftUI

struct ServerView: View {
    let connection: ConnectionModel
    @Environment(AppModel.self) private var appModel
    @State private var editsAccessTokens = false
    @State private var showsServerInfo = false

    var body: some View {
        NavigationSplitView {
            ChannelTreeView(connection: connection)
                .navigationSplitViewColumnWidth(min: 220, ideal: 280)
        } detail: {
            ChatView(connection: connection)
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 0) {
                if let problem = connection.audioProblem {
                    warning(problem)
                }
                if !connection.serverInfo.usesOpus {
                    warning("""
                        Someone joined with a very old Mumble client (before 2013) without Opus. \
                        You may not hear some people until they leave.
                        """)
                    .help("""
                        The server switched to the old CELT codec, which Parley and Mumble 1.5 and \
                        later can't play. Server admins can prevent this with opusthreshold=0.
                        """)
                }
            }
        }
        // The window keeps its title (Window menu, Mission Control), but the toolbar shows a
        // clickable copy: title and subtitle open the server information.
        .navigationTitle(title)
        .toolbar(removing: .title)
        .toolbar { toolbar }
        // SwiftUI puts the buttons right after our title; the title stretches to push them right.
        .onAppear { MainWindowController.shared.setStretchesToolbarTitle(true) }
        .onDisappear { MainWindowController.shared.setStretchesToolbarTitle(false) }
        .sheet(isPresented: $editsAccessTokens) {
            AccessTokensSheet(tokens: connection.accessTokens) { tokens in
                connection.setAccessTokens(tokens)
            }
        }
        .overlay {
            if let reconnect = appModel.reconnect {
                ReconnectOverlay(status: reconnect) { appModel.disconnect() }
            } else if connection.state != .connected {
                ProgressView("Connecting to \(connection.address.host)…")
                    .padding(24)
                    .background(.regularMaterial, in: .rect(cornerRadius: 12))
            }
        }
        .alert("Not Possible", isPresented: noticeBinding) {
            Button("OK") { connection.notice = nil }
        } message: {
            Text(connection.notice ?? "")
        }
    }

    private func warning(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.callout)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
            .background(.yellow.opacity(0.2))
    }

    private var title: String {
        connection.model.channels[ServerModel.rootChannelID]?.name ?? connection.address.host
    }

    private var subtitle: String {
        var parts = [connection.address.host]
        if let version = connection.serverInfo.version { parts.append(version.description) }
        if let latency = connection.latency {
            parts.append("\(Int(latency / .milliseconds(1))) ms")
        }
        if connection.state == .connected {
            parts.append("voice over \(connection.voiceRoute)")
        }
        return parts.joined(separator: " · ")
    }

    private var transmitMode: Binding<TransmitMode> {
        Binding { appModel.transmitMode } set: { appModel.transmitMode = $0 }
    }

    private var noticeBinding: Binding<Bool> {
        Binding { connection.notice != nil } set: { if !$0 { connection.notice = nil } }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            ServerTitleButton(title: title, subtitle: subtitle, isOpen: $showsServerInfo) {
                ServerInfoView(connection: connection)
            }
            // The item is stretched (see MainWindowController); the title stays left.
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .hidingSharedBackground()
        ToolbarItemGroup(placement: .primaryAction) {
            let own = connection.ownUser
            if connection.transmitMode == .pushToTalk {
                PushToTalkButton(connection: connection)
            }
            Menu {
                Picker("Transmit", selection: transmitMode) {
                    ForEach(TransmitMode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.inline)
            } label: {
                Label("Transmit Mode", systemImage: "waveform")
            }
            .help("Transmit mode")
            AudioButton()
            Button {
                editsAccessTokens = true
            } label: {
                Label("Access Tokens", systemImage: "key")
            }
            .help("Access tokens: passwords for protected channels")
            Toggle(isOn: Binding(get: { own?.isSelfMuted ?? false }, set: { _ in connection.toggleSelfMute() })) {
                Label("Mute", systemImage: own?.isSelfMuted == true ? "mic.slash.fill" : "mic.fill")
            }
            .help("Mute your microphone")
            Toggle(isOn: Binding(get: { own?.isSelfDeafened ?? false }, set: { _ in connection.toggleSelfDeafen() })) {
                Label("Deafen", systemImage: own?.isSelfDeafened == true ? "speaker.slash.fill" : "speaker.wave.2.fill")
            }
            .help("Stop hearing others (also mutes)")
            Button {
                appModel.disconnect()
            } label: {
                Label {
                    Text("Disconnect")
                } icon: {
                    Image(systemName: "phone.down.fill").foregroundStyle(.red)
                }
            }
            .help("Disconnect (⌘W)")
        }
    }
}

/// Talks while held, like the push-to-talk key.
private struct PushToTalkButton: View {
    let connection: ConnectionModel

    private var isTalking: Bool {
        connection.model.ownSession.map(connection.talking.contains) ?? false
    }

    var body: some View {
        Label("Push to Talk", systemImage: isTalking ? "mic.circle.fill" : "mic.circle")
            .labelStyle(.titleAndIcon)
            .foregroundStyle(isTalking ? .green : .primary)
            // As tall as the toolbar buttons (36 pt), so a press anywhere on the item counts, not just
            // on the text. Toolbars ignore `maxHeight: .infinity`.
            .padding(.horizontal, 10)
            .frame(minHeight: 36)
            .contentShape(.rect)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        if !connection.isPushToTalkPressed { connection.isPushToTalkPressed = true }
                    }
                    .onEnded { _ in connection.isPushToTalkPressed = false }
            )
            .help("Hold to talk, or hold \(PushToTalkMonitor.keyName)")
            .accessibilityAddTraits(.isButton)
    }
}

/// Shown while Parley tries to get back onto the server.
private struct ReconnectOverlay: View {
    let status: ReconnectStatus
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Label("Connection lost", systemImage: "wifi.exclamationmark").font(.headline)
            Text(status.reason).font(.callout).foregroundStyle(.secondary)
            TimelineView(.periodic(from: .now, by: 1)) { context in
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(progressText(now: context.date)).monospacedDigit()
                }
            }
            Button("Cancel", action: onCancel)
        }
        .padding(24)
        .background(.regularMaterial, in: .rect(cornerRadius: 12))
    }

    private func progressText(now: Date) -> String {
        guard let next = status.nextAttempt else { return "Reconnecting (attempt \(status.attempt))…" }
        let seconds = max(0, Int(next.timeIntervalSince(now).rounded(.up)))
        return "Reconnecting in \(seconds) s…"
    }
}

/// Microphone volume and a self-test, in a popover.

/// The window title and subtitle, as before, but clickable: a light highlight on hover (no
/// round toolbar button) shows it opens the server information.
private struct ServerTitleButton<Info: View>: View {
    let title: String
    let subtitle: String
    @Binding var isOpen: Bool
    @ViewBuilder let info: () -> Info
    @State private var isHovered = false

    var body: some View {
        Button {
            isOpen.toggle()
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 4) {
                    Text(title).font(.headline)
                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .opacity(isHovered || isOpen ? 1 : 0.5)
                }
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                .quaternary.opacity(isOpen ? 0.9 : isHovered ? 0.6 : 0),
                in: .rect(cornerRadius: 6)
            )
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help("Server and connection details")
        .accessibilityLabel("\(title), \(subtitle). Server information")
        .popover(isPresented: $isOpen, arrowEdge: .bottom, content: info)
    }
}

extension ToolbarContent {
    /// No glass capsule behind the item (macOS 26 and later).
    @ToolbarContentBuilder func hidingSharedBackground() -> some ToolbarContent {
        if #available(macOS 26, *) {
            sharedBackgroundVisibility(.hidden)
        } else {
            self
        }
    }
}
