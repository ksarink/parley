import Foundation
import MumbleCore
import Observation

/// UI-facing mirror of one `Session`. Consumes its events on the main actor.
@MainActor @Observable
final class ConnectionModel {
    private(set) var state: SessionState = .idle
    private(set) var model = ServerModel()
    private(set) var serverInfo = ServerInfo()
    private(set) var messages: [ChatMessage] = []
    private(set) var latency: Duration?
    /// Last permission error, shown briefly.
    var notice: String?

    let address: ServerAddress
    @ObservationIgnored private let session: Session
    @ObservationIgnored private var eventsTask: Task<Void, Never>?

    init(configuration: SessionConfiguration) {
        address = configuration.address
        session = Session(configuration: configuration)
    }

    var ownUser: User? { model.ownUser }

    func start() {
        let session = session
        eventsTask = Task { [weak self] in
            for await event in session.events {
                self?.apply(event)
            }
        }
        Task { await session.connect() }
    }

    func disconnect() {
        let session = session
        Task { await session.disconnect() }
    }

    func join(_ channelID: ChannelID) {
        let session = session
        Task { await session.joinChannel(channelID) }
    }

    func toggleSelfMute() {
        guard let own = ownUser else { return }
        let mute = !own.isSelfMuted
        // Unmuting also undeafens, as in desktop Mumble.
        let deafen = mute ? own.isSelfDeafened : false
        let session = session
        Task { await session.setSelfMute(mute, deafen: deafen) }
    }

    func toggleSelfDeafen() {
        guard let own = ownUser else { return }
        let deafen = !own.isSelfDeafened
        let session = session
        Task { await session.setSelfMute(deafen || own.isSelfMuted, deafen: deafen) }
    }

    func sendMessage(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let channelID = ownUser?.channelID else { return }
        let session = session
        // Plain text: escape so the server/other clients don't interpret it as HTML.
        let escaped = trimmed
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\n", with: "<br>")
        Task { await session.sendTextMessage(escaped, toChannel: channelID) }
        if let own = ownUser {
            messages.append(ChatMessage(
                date: Date(), sender: own.id, senderName: own.name,
                channelIDs: [channelID], isPrivate: false, html: escaped
            ))
        }
    }

    private func apply(_ event: SessionEvent) {
        switch event {
        case .state(let state): self.state = state
        case .model(let model): self.model = model
        case .serverInfo(let info): serverInfo = info
        case .textMessage(let message): messages.append(message)
        case .permissionDenied(let text): notice = text
        case .latency(let latency): self.latency = latency
        }
    }
}
