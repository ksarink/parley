import MumbleCore
import SwiftUI

/// The window while not connected: favorite and recent servers on the left, the connect
/// form on the right.
struct StartView: View {
    @Binding var form: ConnectForm
    let error: String?
    let onConnect: () -> Void
    @Environment(AppModel.self) private var appModel

    var body: some View {
        NavigationSplitView {
            ServerSidebar(form: $form, onConnect: onConnect)
                .navigationSplitViewColumnWidth(min: 200, ideal: 240)
                .toolbar {
                    // In the sidebar's part of the toolbar, next to the button that hides it.
                    ToolbarItem {
                        PublicServersButton(form: $form, onConnect: onConnect)
                    }
                }
        } detail: {
            ConnectView(
                form: $form, error: error,
                isFavorite: appModel.servers.isFavorite(SavedServer(form)),
                onToggleFavorite: { appModel.servers.toggleFavorite(SavedServer(form)) },
                onConnect: onConnect
            )
        }
        .navigationTitle("Parley")
        .toolbar {
            ToolbarItem {
                AudioButton()
            }
            ToolbarItem {
                Button("New Server", systemImage: "plus") {
                    form.host = ""
                    form.port = ServerAddress.defaultPort
                    form.password = ""
                }
                .help("Connect to another server")
            }
        }
    }
}

private struct ServerSidebar: View {
    @Binding var form: ConnectForm
    let onConnect: () -> Void
    @Environment(AppModel.self) private var appModel
    @State private var selection: SavedServer.ID?

    private var servers: ServerList { appModel.servers }

    var body: some View {
        List(selection: $selection) {
            Section("Favorites") {
                if servers.favorites.isEmpty {
                    Text("Click \(Image(systemName: "heart")) to keep a server here.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                ForEach(servers.favorites) { server in
                    ServerRow(
                        server: server, isFavorite: true, status: appModel.serverStatus.status(of: server),
                        certificate: appModel.serverStatus.certificate(of: server)
                    ) {
                        servers.toggleFavorite(server)
                    }
                }
                .onMove { servers.moveFavorites(from: $0, to: $1) }
            }
            if !servers.recents.isEmpty {
                Section("Recent") {
                    ForEach(servers.recents) { server in
                        ServerRow(
                            server: server, isFavorite: false, status: appModel.serverStatus.status(of: server),
                            certificate: appModel.serverStatus.certificate(of: server)
                        ) {
                            servers.toggleFavorite(server)
                        }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        // Restarts (and pings at once) whenever the list changes.
        .task(id: servers.favorites + servers.recents) {
            await appModel.serverStatus.run(for: servers.favorites + servers.recents)
        }
        .contextMenu(forSelectionType: SavedServer.ID.self) { ids in
            if let server = server(ids) {
                Button("Connect") { select(server, connect: true) }
                Button(servers.isFavorite(server) ? "Remove from Favorites" : "Add to Favorites") {
                    servers.toggleFavorite(server)
                }
                if !servers.isFavorite(server) {
                    Button("Remove from Recent") { servers.remove(server) }
                }
            }
        } primaryAction: { ids in
            // Double-click or Return connects.
            if let server = server(ids) { select(server, connect: true) }
        }
        .onDeleteCommand {
            if let server = server([selection].compactMap { $0 }) { servers.remove(server) }
        }
        .onChange(of: selection) { _, id in
            if let server = server([id].compactMap { $0 }) { select(server, connect: false) }
        }
        .onChange(of: form, initial: true) { _, form in
            // Highlight the server the form shows, also after editing it by hand.
            let id = SavedServer(form).id
            selection = (servers.favorites + servers.recents).contains { $0.id == id } ? id : nil
        }
    }

    private func server(_ ids: some Collection<SavedServer.ID>) -> SavedServer? {
        guard let id = ids.first else { return nil }
        return (servers.favorites + servers.recents).first { $0.id == id }
    }

    /// Fills the form with the server (password left empty) and optionally connects.
    private func select(_ server: SavedServer, connect: Bool) {
        if SavedServer(form).id != server.id {
            form.host = server.host
            form.port = server.port
            form.username = server.username
            form.password = ""
        }
        form.identityID = server.identityID
        if connect { onConnect() }
    }
}

private struct ServerRow: View {
    let server: SavedServer
    let isFavorite: Bool
    let status: ServerStatusMonitor.Status?
    let certificate: ServerCertificateDetails?
    let onToggleFavorite: () -> Void
    @Environment(AppModel.self) private var appModel
    @State private var isHovering = false
    @State private var showsDetails = false

    var body: some View {
        HStack {
            // A non-default port goes next to the host; only when that doesn't fit, next to the
            // username.
            ViewThatFits(in: .horizontal) {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 0) {
                        Text(displayName)
                        if let port {
                            Text(verbatim: ":\(port)").monospacedDigit().foregroundStyle(.tertiary)
                        }
                    }
                    .fixedSize()
                    username
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(displayName).lineLimit(1).truncationMode(server.name == nil ? .middle : .tail)
                    HStack(spacing: 4) {
                        username
                        if let port {
                            Text(verbatim: "·").foregroundStyle(.tertiary)
                            Text(verbatim: String(port)).monospacedDigit().foregroundStyle(.tertiary).fixedSize()
                        }
                    }
                    .font(.caption)
                }
            }
            Spacer(minLength: 4)
            if let status {
                // Resting the mouse here shows everything about the server, beside the row.
                ServerStatusView(status: status, certificate: certificate, certificateChange: certificateChange)
                    .contentShape(.rect)
                    .onHover(perform: hover)
            }
            FavoriteToggle(isFavorite: isFavorite, action: onToggleFavorite)
        }
        .padding(.vertical, 2)
        .popover(isPresented: $showsDetails, arrowEdge: .trailing) {
            ServerSummaryView(title: title, status: status, certificate: certificate, certificateChange: certificateChange)
        }
    }

    /// Whether connecting would show the changed-certificate warning.
    private var certificateChange: PreviousServerTrust {
        guard let certificate else { return .none }
        return appModel.trustStore.certificateChange(of: certificate, host: server.host, port: server.port)
    }

    private var title: String {
        port.map { "\(server.host):\($0)" } ?? server.host
    }

    /// A short delay, like a tooltip, so moving the mouse across doesn't flash it.
    private func hover(_ hovering: Bool) {
        isHovering = hovering
        guard hovering else {
            showsDetails = false
            return
        }
        Task {
            try? await Task.sleep(for: .milliseconds(400))
            if isHovering { showsDetails = true }
        }
    }

    /// Only shown when it isn't Mumble's default.
    private var port: UInt16? {
        server.port == ServerAddress.defaultPort ? nil : server.port
    }

    /// Its name in the public server list, otherwise the host. The details always show the host.
    private var displayName: String { server.name ?? server.host }

    private var username: some View {
        Text(server.username).font(.caption).foregroundStyle(.secondary).lineLimit(1)
    }
}

/// A heart: empty when not a favorite, filled when it is.
struct FavoriteToggle: View {
    let isFavorite: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: isFavorite ? "heart.fill" : "heart")
                .foregroundStyle(isFavorite ? AnyShapeStyle(.pink) : AnyShapeStyle(.secondary))
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.borderless)
        .help(isFavorite ? "Remove from Favorites" : "Add to Favorites")
        .accessibilityLabel(isFavorite ? "Remove from Favorites" : "Add to Favorites")
    }
}

/// Users and ping time from the server's UDP ping, or a hint that it didn't answer.
private struct ServerStatusView: View {
    let status: ServerStatusMonitor.Status
    let certificate: ServerCertificateDetails?
    let certificateChange: PreviousServerTrust

    var body: some View {
        switch status {
        case .reachable(let result):
            let milliseconds = Int((result.latency / .milliseconds(1)).rounded())
            VStack(alignment: .trailing, spacing: 1) {
                HStack(spacing: 4) {
                    if let certificate {
                        CertificateBadge(isSystemTrusted: certificate.isSystemTrusted, isChanged: certificateChange.isChange)
                    }
                    Label("\(result.users)", systemImage: "person.fill")
                        .labelStyle(.titleAndIcon)
                        .foregroundStyle(result.users > 0 ? .primary : .secondary)
                }
                Text("\(milliseconds) ms")
                    .foregroundStyle(milliseconds < 100 ? Color.secondary : milliseconds < 250 ? .orange : .red)
            }
            .font(.caption)
            .monospacedDigit()
            .fixedSize()
        case .unreachable:
            Image(systemName: "exclamationmark.circle")
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityLabel("No answer")
        }
    }
}
