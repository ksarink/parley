import AppKit
import MumbleCore
import SwiftUI

/// Icon in the menu bar: shows whether we're connected, muted, deafened or talking.
///
/// Every state is drawn into the same fixed-size image (as wide as the widest symbol), so
/// the menu bar item keeps its width and the icons next to it don't shift.
struct MenuBarLabel: View {
    let appModel: AppModel

    var body: some View {
        if let image = MenuBarIcons.image(for: symbol, talking: isTalking) {
            Image(nsImage: image)
                .accessibilityLabel(isTalking ? "Parley, talking" : "Parley")
        } else {
            Image(systemName: symbol)
        }
    }

    private var isTalking: Bool {
        guard let connection = appModel.connection, let own = connection.model.ownSession else { return false }
        return symbol == MenuBarIcons.connected && connection.talking.contains(own)
    }

    private var symbol: String {
        guard let connection = appModel.connection, connection.state.isActive || appModel.reconnect != nil,
              let own = connection.ownUser else {
            return MenuBarIcons.disconnected
        }
        if own.isSelfDeafened || own.isDeafened { return MenuBarIcons.deafened }
        if own.isSelfMuted || own.isMuted || own.isSuppressed { return MenuBarIcons.muted }
        return MenuBarIcons.connected
    }
}

@MainActor
private enum MenuBarIcons {
    static let disconnected = "person.wave.2"
    static let connected = "person.wave.2.fill"
    static let muted = "mic.slash.fill"
    static let deafened = "speaker.slash.fill"
    private static let all = [disconnected, connected, muted, deafened]

    /// Big enough for every symbol at its default size.
    private static let canvas: NSSize = all.reduce(into: NSSize.zero) { size, name in
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil) else { return }
        size.width = max(size.width, image.size.width)
        size.height = max(size.height, image.size.height)
    }

    private static var cache: [String: NSImage] = [:]

    /// A template image (macOS picks black or white) or, while talking, a green one.
    static func image(for symbol: String, talking: Bool) -> NSImage? {
        let key = talking ? symbol + ".talking" : symbol
        if let cached = cache[key] { return cached }
        var symbolImage = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        if talking {
            symbolImage = symbolImage?.withSymbolConfiguration(.init(paletteColors: [.systemGreen]))
        }
        guard let symbolImage, canvas != .zero else { return nil }
        let canvas = canvas
        let image = NSImage(size: canvas, flipped: false) { _ in
            let origin = NSPoint(
                x: ((canvas.width - symbolImage.size.width) / 2).rounded(),
                y: ((canvas.height - symbolImage.size.height) / 2).rounded()
            )
            symbolImage.draw(in: NSRect(origin: origin, size: symbolImage.size))
            return true
        }
        image.isTemplate = !talking
        cache[key] = image
        return image
    }
}

/// The menu bar menu: status, mute/deafen, transmit mode, connect to a saved server.
struct MenuBarMenu: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        @Bindable var appModel = appModel
        // Status first (grey, not clickable), then the way back to the window.
        if let connection = activeConnection {
            Text(status(of: connection))
            if let channel = channelName(of: connection) {
                Text("Channel: \(channel)")
            }
        } else {
            Text("Not Connected")
        }
        Divider()
        Button("Open Parley") { showWindow() }
        if let connection = activeConnection {
            Divider()
            Toggle("Mute", isOn: Binding {
                connection.ownUser?.isSelfMuted ?? false
            } set: { _ in connection.toggleSelfMute() })
            .disabled(connection.state != .connected)
            Toggle("Deafen", isOn: Binding {
                connection.ownUser?.isSelfDeafened ?? false
            } set: { _ in connection.toggleSelfDeafen() })
            .disabled(connection.state != .connected)
            Picker("Transmit", selection: $appModel.transmitMode) {
                ForEach(TransmitMode.allCases) { Text($0.title).tag($0) }
            }
            Divider()
            Button("Disconnect") { appModel.disconnect() }
        } else {
            let servers = appModel.servers.favorites + appModel.servers.recents
            if !servers.isEmpty {
                Divider()
                Menu("Connect To") {
                    ForEach(appModel.servers.favorites) { server in
                        Button(title(of: server)) { connect(to: server) }
                    }
                    if !appModel.servers.favorites.isEmpty, !appModel.servers.recents.isEmpty {
                        Divider()
                    }
                    ForEach(appModel.servers.recents) { server in
                        Button(title(of: server)) { connect(to: server) }
                    }
                }
            }
        }
        Divider()
        SettingsLink { Text("Settings…") }
        Divider()
        Button("Quit Parley") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

    private var activeConnection: ConnectionModel? {
        guard let connection = appModel.connection,
              connection.state.isActive || appModel.reconnect != nil else { return nil }
        return connection
    }

    private func status(of connection: ConnectionModel) -> String {
        if appModel.reconnect != nil { return "Reconnecting to \(connection.address.host)…" }
        return switch connection.state {
        case .connected: "Connected to \(connection.address.host)"
        default: "Connecting to \(connection.address.host)…"
        }
    }

    private func channelName(of connection: ConnectionModel) -> String? {
        guard let id = connection.ownUser?.channelID, let channel = connection.model.channels[id] else { return nil }
        return channel.name.isEmpty ? "Root" : channel.name
    }

    private func title(of server: SavedServer) -> String {
        let port = server.port == ServerAddress.defaultPort ? "" : ":\(server.port)"
        return "\(server.host)\(port) (\(server.username))"
    }

    private func connect(to server: SavedServer) {
        var form = ConnectForm()
        form.host = server.host
        form.port = server.port
        form.username = server.username
        form.identityID = server.identityID
        form.save()
        Task { await appModel.connect(form) }
        showWindow()
    }

    private func showWindow() {
        if !MainWindowController.shared.show() {
            openWindow(id: ParleyApp.mainWindowID)
            NSApp.activate()
        }
    }
}
