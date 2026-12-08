import Foundation
import MumbleAudio
import MumbleCore
import Observation

/// App-wide state: the connect form, the client identity, and the active connection.
@MainActor @Observable
final class AppModel {
    var connection: ConnectionModel?
    var identityError: String?
    var transmitMode = TransmitMode.load() {
        didSet {
            transmitMode.save()
            connection?.transmitMode = transmitMode
        }
    }

    /// Echo cancellation via Apple's voice processing. Off by default because macOS then turns
    /// down other apps' audio.
    var echoCancellation = UserDefaults.standard.bool(forKey: "EchoCancellation") {
        didSet {
            UserDefaults.standard.set(echoCancellation, forKey: "EchoCancellation")
            audio?.usesVoiceProcessing = echoCancellation
        }
    }

    @ObservationIgnored let trustStore = TrustOnFirstUseStore()
    @ObservationIgnored private let identityStore = IdentityStore()
    /// One audio engine for the app; the active connection uses it.
    @ObservationIgnored private let audio = try? AudioEngine()
    @ObservationIgnored private var pushToTalk: PushToTalkMonitor?

    init() {
        audio?.usesVoiceProcessing = echoCancellation
        pushToTalk = PushToTalkMonitor { [weak self] pressed in
            self?.connection?.isPushToTalkPressed = pressed
        }
    }

    /// Connects with the given form values. Creates the client certificate on first use.
    func connect(_ form: ConnectForm) async {
        connection?.disconnect()

        let identity: ClientIdentity?
        do {
            identity = try await loadIdentity(commonName: form.username)
            identityError = nil
        } catch {
            // Connecting without a certificate still works, but the user cannot register.
            identityError = "Client certificate unavailable: \(error)"
            identity = nil
        }

        let configuration = SessionConfiguration(
            address: ServerAddress(host: form.host.trimmingCharacters(in: .whitespaces), port: form.port),
            username: form.username,
            password: form.password,
            identity: identity,
            trust: trustStore
        )
        let connection = ConnectionModel(configuration: configuration, audio: audio, transmitMode: transmitMode)
        self.connection = connection
        connection.start()
    }

    /// Accepts the server certificate the user confirmed, then reconnects.
    func trustAndReconnect(_ certificate: ServerCertificateInfo, form: ConnectForm) async {
        trustStore.trust(certificate)
        await connect(form)
    }

    private func loadIdentity(commonName: String) async throws -> ClientIdentity {
        let store = identityStore
        // RSA key generation and keychain access are slow-ish; keep them off the main thread.
        return try await Task.detached(priority: .userInitiated) {
            try store.loadOrCreate(commonName: commonName)
        }.value
    }
}

/// The connect form, persisted between launches.
struct ConnectForm: Codable, Equatable {
    var host = ""
    var port: UInt16 = ServerAddress.defaultPort
    var username = NSFullUserName().split(separator: " ").first.map(String.init) ?? ""
    var password = ""

    var isValid: Bool {
        !host.trimmingCharacters(in: .whitespaces).isEmpty && !username.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private static let defaultsKey = "LastConnectForm"

    static func load() -> ConnectForm {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              var form = try? JSONDecoder().decode(ConnectForm.self, from: data) else {
            return ConnectForm()
        }
        form.password = "" // never persisted
        return form
    }

    func save() {
        var copy = self
        copy.password = ""
        if let data = try? JSONEncoder().encode(copy) {
            UserDefaults.standard.set(data, forKey: Self.defaultsKey)
        }
    }
}
