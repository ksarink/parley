import Foundation
import Synchronization

/// Sends our own audio to the server.
///
/// Callable from any thread — in practice the audio encoder's thread, so packets go out in
/// the order they were encoded without hopping through the `Session` actor. The session
/// configures it once the connection is synchronised and closes it on disconnect.
public final class VoiceSender: Sendable {
    private struct State {
        var channel: ControlChannel?
        var format: VoiceProtocol = .legacy
        /// False while we are muted by ourselves or the server: nothing is sent then.
        var isAllowed = false
    }

    private let state = Mutex(State())

    init() {}

    /// Whether audio would currently be sent. A hint for the capture side; `send` checks again.
    public var canTransmit: Bool {
        state.withLock { $0.channel != nil && $0.isAllowed }
    }

    /// Sends one audio packet through the TCP tunnel. Returns `false` if it was dropped
    /// (not connected, muted, or too large).
    @discardableResult
    public func send(_ packet: AudioPacket) -> Bool {
        let (channel, format) = state.withLock { state -> (ControlChannel?, VoiceProtocol) in
            state.isAllowed ? (state.channel, state.format) : (nil, state.format)
        }
        guard let channel,
              let payload = VoiceCodec.encode(.audio(packet), as: format, direction: .clientToServer) else {
            return false
        }
        channel.send(Frame(type: MessageType.udpTunnel.rawValue, payload: payload))
        return true
    }

    // MARK: - Session side

    func open(channel: ControlChannel, format: VoiceProtocol) {
        state.withLock {
            $0.channel = channel
            $0.format = format
        }
    }

    func setAllowed(_ allowed: Bool) {
        state.withLock { $0.isAllowed = allowed }
    }

    func close() {
        state.withLock { $0 = State() }
    }
}
