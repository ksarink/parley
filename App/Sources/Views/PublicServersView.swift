import AppKit
import MumbleCore
import SwiftUI

/// Toolbar button that shows Mumble's public server list in a popover.
struct PublicServersButton: View {
    @Binding var form: ConnectForm
    let onConnect: () -> Void
    @Environment(AppModel.self) private var appModel
    @State private var isShown = false

    var body: some View {
        Button {
            isShown.toggle()
        } label: {
            Label("Public Servers", systemImage: "globe")
        }
        .help("Public servers")
        .popover(isPresented: $isShown, arrowEdge: .bottom) {
            PublicServersView(form: $form) {
                isShown = false
                if form.isValid { onConnect() }
            }
            .environment(appModel)
        }
    }
}

/// Selecting a server fills the connect form; double-click or Return connects.
private struct PublicServersView: View {
    @Binding var form: ConnectForm
    let onConnect: () -> Void
    @Environment(AppModel.self) private var appModel
    @State private var search = ""
    @State private var location = Location.everywhere
    @State private var onlyWithUsers = false
    @State private var selection: PublicServer.ID?
    @State private var sortOrder: [KeyPathComparator<PublicServerRow>] = []

    private enum Location: Hashable {
        case everywhere
        case continent(String)
        case country(String)
    }

    private var model: PublicServers { appModel.publicServers }

    var body: some View {
        VStack(spacing: 0) {
            filters.padding(12)
            Divider()
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            footer.padding(12)
        }
        .frame(width: 600, height: 460)
        .task { await model.load() }
        .task(id: PingTrigger(isOn: model.showsStatus, servers: model.servers.count)) {
            if model.showsStatus, !model.servers.isEmpty { await model.runPings() }
        }
        .onChange(of: model.showsStatus) { _, shows in
            // The columns and the filter go away, so they mustn't have an effect anymore.
            if !shows {
                sortOrder = []
                onlyWithUsers = false
            }
        }
        .onChange(of: selection) { _, address in
            if let address { fill(address) }
        }
    }

    private struct PingTrigger: Equatable {
        let isOn: Bool
        let servers: Int
    }

    // MARK: - Parts

    private var filters: some View {
        HStack {
            TextField("Search", text: $search, prompt: Text("Search by name or address"))
                .textFieldStyle(.roundedBorder)
                .labelsHidden()
            Picker("Location", selection: $location) {
                Text("Everywhere").tag(Location.everywhere)
                Section("Continents") {
                    ForEach(Self.continents, id: \.code) { Text($0.name).tag(Location.continent($0.code)) }
                }
                Section("Countries") {
                    ForEach(countries, id: \.code) { Text($0.name).tag(Location.country($0.code)) }
                }
            }
            .labelsHidden()
            .frame(width: 170)
            if model.showsStatus {
                Toggle("With users", isOn: $onlyWithUsers)
                    .help("Only show servers with someone on them")
            }
        }
    }

    @ViewBuilder private var content: some View {
        if model.servers.isEmpty {
            if model.loadFailed {
                ContentUnavailableView {
                    Label("Couldn't Load the Server List", systemImage: "wifi.exclamationmark")
                } actions: {
                    Button("Try Again") { Task { await model.load() } }
                }
            } else {
                ProgressView()
            }
        } else {
            let rows = rows
            table(rows).overlay {
                if rows.isEmpty { ContentUnavailableView("No Matching Servers", systemImage: "magnifyingglass") }
            }
        }
    }

    private func table(_ rows: [PublicServerRow]) -> some View {
        Table(rows, selection: $selection, sortOrder: $sortOrder) {
            TableColumn("Name", value: \.server.name, comparator: .localizedStandard) { row in
                Text(row.server.name).lineLimit(1).help("\(row.server.name)\n\(row.address)")
            }
            TableColumn("Country", value: \.country, comparator: .localizedStandard) { row in
                Text("\(row.flag) \(row.country)").lineLimit(1)
            }
            .width(min: 80, ideal: 130)
            if model.showsStatus {
                TableColumn("Users", value: \.users) { row in
                    Text(row.usersText).monospacedDigit().lineLimit(1)
                }
                .width(80)
                TableColumn("Ping", value: \.milliseconds) { row in
                    Text(row.pingText).monospacedDigit().foregroundStyle(.secondary)
                }
                .width(70)
            }
            TableColumn("") { row in
                let saved = saved(row.server)
                FavoriteToggle(isFavorite: appModel.servers.isFavorite(saved)) {
                    appModel.servers.toggleFavorite(saved)
                }
                // A favorite belongs to a username.
                .disabled(saved.username.isEmpty)
            }
            .width(24)
        }
        // A new table when the columns change: the old one would keep its column widths and push
        // the last columns out of view.
        .id(model.showsStatus)
        .contextMenu(forSelectionType: PublicServer.ID.self) { ids in
            if let address = ids.first {
                Button("Connect") { connect(address) }
                if let website = model.servers.first(where: { $0.address == address })?.website {
                    Button("Open Website") { NSWorkspace.shared.open(website) }
                        .help(website.absoluteString)
                }
            }
        } primaryAction: { ids in
            if let address = ids.first { connect(address) }
        }
    }

    private var footer: some View {
        @Bindable var model = model
        return HStack(alignment: .firstTextBaseline) {
            Toggle(isOn: $model.showsStatus) {
                Text("Show users and ping")
                Text("Contacts every server in the list, so each of them sees your IP address.")
            }
            Spacer()
            Text("\(model.servers.count) servers")
                .foregroundStyle(.secondary)
                .opacity(model.servers.isEmpty ? 0 : 1)
        }
    }

    // MARK: - Rows

    private var rows: [PublicServerRow] {
        let search = search.trimmingCharacters(in: .whitespaces)
        let rows = model.servers
            .filter { server in
                switch location {
                case .everywhere: true
                case .continent(let code): server.continentCode == code
                case .country(let code): server.countryCode == code
                }
            }
            .filter {
                search.isEmpty || $0.name.localizedStandardContains(search)
                    || $0.address.host.localizedStandardContains(search)
            }
            .map { PublicServerRow(server: $0, status: model.showsStatus ? model.statuses[$0.address] : nil) }
            .filter { !onlyWithUsers || $0.users > 0 }
        return sortOrder.isEmpty ? rows : rows.sorted(using: sortOrder)
    }

    private static let continents: [(code: String, name: String)] = [
        ("AF", "Africa"), ("AS", "Asia"), ("EU", "Europe"), ("NA", "North America"), ("OC", "Oceania"), ("SA", "South America"),
    ]

    private var countries: [(code: String, name: String)] {
        var names: [String: String] = [:]
        for server in model.servers where !server.countryCode.isEmpty {
            names[server.countryCode] = server.localizedCountry
        }
        return names.map { (code: $0.key, name: $0.value) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    // MARK: - Actions

    private func saved(_ server: PublicServer) -> SavedServer {
        SavedServer(
            host: server.address.host, port: server.address.port, username: form.username,
            identityID: form.identityID, name: server.name
        )
    }

    private func fill(_ address: ServerAddress) {
        // The password belongs to the server that was in the form.
        if form.host.lowercased() != address.host || form.port != address.port { form.password = "" }
        form.host = address.host
        form.port = address.port
    }

    private func connect(_ address: ServerAddress) {
        fill(address)
        onConnect()
    }
}

private struct PublicServerRow: Identifiable {
    let server: PublicServer
    let country: String
    let flag: String
    /// −1 while unknown, so those sort below empty servers.
    let users: Int
    /// Infinite while unknown.
    let milliseconds: Double
    let usersText: String
    let pingText: String

    var id: PublicServer.ID { server.id }

    var address: String {
        let address = server.address
        return address.port == ServerAddress.defaultPort ? address.host : "\(address.host):\(address.port)"
    }

    init(server: PublicServer, status: ServerStatusMonitor.Status?) {
        self.server = server
        country = server.localizedCountry
        flag = server.flag
        switch status {
        case .reachable(let result):
            users = result.users
            milliseconds = result.latency / .milliseconds(1)
            usersText = "\(result.users) / \(result.maxUsers)"
            pingText = "\(Int(milliseconds.rounded())) ms"
        case .unreachable:
            (users, milliseconds, usersText, pingText) = (-1, .infinity, "–", "No answer")
        case nil:
            (users, milliseconds, usersText, pingText) = (-1, .infinity, "", "")
        }
    }
}

private extension PublicServer {
    var localizedCountry: String {
        if !countryCode.isEmpty, let name = Locale.current.localizedString(forRegionCode: countryCode) { return name }
        return country.isEmpty ? "Unknown" : country
    }

    /// The flag emoji: the two letters as regional indicator symbols.
    var flag: String {
        guard !countryCode.isEmpty else { return "🌐" }
        return String(String.UnicodeScalarView(countryCode.unicodeScalars.compactMap { Unicode.Scalar(0x1F1E6 + $0.value - 65) }))
    }
}
