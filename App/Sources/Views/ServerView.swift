import MumbleCore
import SwiftUI

struct ServerView: View {
    let connection: ConnectionModel
    @Environment(AppModel.self) private var appModel

    var body: some View {
        NavigationSplitView {
            ChannelTreeView(connection: connection)
                .navigationSplitViewColumnWidth(min: 220, ideal: 280)
        } detail: {
            ChatView(connection: connection)
        }
        .safeAreaInset(edge: .bottom) {
            if let problem = connection.audioProblem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(.yellow.opacity(0.2))
            }
        }
        .navigationTitle(connection.model.channels[ServerModel.rootChannelID]?.name ?? connection.address.host)
        .navigationSubtitle(subtitle)
        .toolbar { toolbar }
        .overlay {
            if let reconnect = appModel.reconnect {
                ReconnectOverlay(status: reconnect) { appModel.disconnect() }
            } else if connection.state != .connected {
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
        ToolbarItemGroup {
            let own = connection.ownUser
            if connection.transmitMode == .pushToTalk {
                PushToTalkButton(connection: connection)
            }
            Menu {
                Picker("Transmit", selection: transmitMode) {
                    ForEach(TransmitMode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.inline)
                Divider()
                Toggle("Echo Cancellation", isOn: Binding {
                    appModel.echoCancellation
                } set: {
                    appModel.echoCancellation = $0
                })
                Text("For speakers without headphones. Lowers other apps' volume.")
            } label: {
                Label("Transmit Mode", systemImage: "waveform")
            }
            .help("Transmit mode and echo cancellation")
            MicrophoneButton(connection: connection)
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
                Label("Disconnect", systemImage: "phone.down.fill")
            }
            .help("Disconnect")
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
            .padding(.horizontal, 6)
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
private struct MicrophoneButton: View {
    let connection: ConnectionModel
    @Environment(AppModel.self) private var appModel
    @State private var isShown = false

    var body: some View {
        Button {
            isShown.toggle()
        } label: {
            Label("Microphone", systemImage: "slider.horizontal.3")
        }
        .help("Microphone volume and test")
        .popover(isPresented: $isShown, arrowEdge: .bottom) {
            MicrophonePanel(connection: connection)
                .environment(appModel)
        }
        .onChange(of: isShown) { _, shown in
            if !shown { connection.microphoneTest?.cancel() }
        }
    }
}

private struct MicrophonePanel: View {
    @Bindable var connection: ConnectionModel
    @Environment(AppModel.self) private var appModel

    var body: some View {
        @Bindable var appModel = appModel
        VStack(alignment: .leading, spacing: 14) {
            Picker("Microphone", selection: $appModel.microphoneID) {
                Text(defaultLabel).tag(String?.none)
                Divider()
                ForEach(appModel.microphones) { device in
                    Text(device.name).tag(Optional(device.id))
                }
                if let chosen = appModel.microphoneID, !appModel.microphones.contains(where: { $0.id == chosen }) {
                    Text("Not Connected").tag(Optional(chosen))
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Volume")
                    Spacer()
                    Text(volumeText).monospacedDigit().foregroundStyle(.secondary)
                }
                Slider(value: $appModel.microphoneVolume, in: AppModel.microphoneVolumeRange, step: 1) {
                    Text("Volume")
                } minimumValueLabel: {
                    Image(systemName: "speaker.fill")
                } maximumValueLabel: {
                    Image(systemName: "speaker.wave.3.fill")
                }
                .labelsHidden()
                .onTapGesture(count: 2) { appModel.microphoneVolume = 0 }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Level").font(.caption).foregroundStyle(.secondary)
                TimelineView(.animation(minimumInterval: 1.0 / 20)) { _ in
                    LevelMeter(level: connection.microphoneLevel)
                }
            }

            MicrophoneTestButton(test: connection.microphoneTest)
            Text(hint)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(width: 280)
    }

    private var defaultLabel: String {
        appModel.defaultMicrophone.map { "System Default (\($0.name))" } ?? "System Default"
    }

    private var volumeText: String {
        let value = Int(appModel.microphoneVolume)
        return value > 0 ? "+\(value) dB" : "\(value) dB"
    }

    private var hint: String {
        if connection.ownUser?.isSelfDeafened == true { return "You are deafened, so you won't hear the test." }
        return """
            Records 5 seconds, then plays them back as others hear you. Speech should mostly \
            reach the green part of the meter. Double-click the slider to reset it.
            """
    }
}

private struct MicrophoneTestButton: View {
    let test: MicrophoneTest?

    var body: some View {
        if let test {
            switch test.phase {
            case .idle:
                Button("Test Microphone", systemImage: "record.circle") { test.start() }
            case .recording(let until):
                HStack {
                    Image(systemName: "record.circle.fill").foregroundStyle(.red)
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        let seconds = max(0, Int(until.timeIntervalSince(context.date).rounded(.up)))
                        Text("Speak now… \(seconds) s").monospacedDigit()
                    }
                    Spacer()
                    Button("Stop") { test.cancel() }
                }
            case .playing:
                HStack {
                    Image(systemName: "speaker.wave.2.fill").foregroundStyle(.tint)
                    Text("Playing back…")
                    Spacer()
                    Button("Stop") { test.cancel() }
                }
            }
        }
    }
}

/// Horizontal level bar: grey below speech, green for good speech levels, orange when loud.
private struct LevelMeter: View {
    let level: Float

    var body: some View {
        // −60 dBFS … 0 dBFS.
        let fraction = CGFloat(max(0, min(1, (level + 60) / 60)))
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule()
                    .fill(color)
                    .frame(width: geometry.size.width * fraction)
            }
        }
        .frame(height: 8)
        .accessibilityLabel("Microphone level")
        .accessibilityValue("\(Int(level)) dB")
    }

    private var color: Color {
        switch level {
        case ..<(-30): .gray
        case ..<(-8): .green
        default: .orange
        }
    }
}
