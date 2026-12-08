import MumbleProto
import os

/// UDP voice encryption keys from the server (`CryptSetup`).
extension Session {
    func handleCryptSetup(_ message: MumbleProto_CryptSetup) {
        if message.hasKey, message.hasClientNonce, message.hasServerNonce {
            // Initial key, or a re-key.
            cryptParameters = CryptParameters(key: message.key, clientNonce: message.clientNonce, serverNonce: message.serverNonce)
            if !configuration.allowsUDP {
                cryptLog.notice("UDP disabled; voice stays on TCP")
            } else if let endpoints = channel?.endpoints {
                voice.setUpUDP(
                    key: message.key, clientNonce: message.clientNonce, serverNonce: message.serverNonce, endpoints: endpoints
                )
            }
        } else if message.hasServerNonce {
            // Answer to our resync request.
            voice.resync(serverNonce: message.serverNonce)
        } else if let nonce = voice.encryptNonce {
            // The server lost sync with our packets and asks for our nonce.
            var reply = MumbleProto_CryptSetup()
            reply.clientNonce = nonce
            send(.cryptSetup, reply)
        }
    }
}

private let cryptLog = Logger(subsystem: "Parley", category: "Session")
