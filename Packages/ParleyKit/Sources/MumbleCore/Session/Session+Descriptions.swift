import MumbleProto

/// Turning errors and server messages into what the UI shows.
extension Session {
    static func reason(for error: any Error) -> DisconnectReason {
        switch error as? ControlChannelError {
        case .untrustedCertificate(let info): .untrustedCertificate(info)
        case .connectionFailed(let message): .connectionFailed(message)
        case .closedByServer: .closedByServer
        case .framing(let framing): .protocolError(String(describing: framing))
        case .timedOut: .timedOut
        case nil: .connectionFailed(error.localizedDescription)
        }
    }

    static func describe(_ message: MumbleProto_PermissionDenied) -> String {
        if message.hasReason, !message.reason.isEmpty { return message.reason }
        return switch message.type {
        case .permission: "You don't have permission to do that."
        case .channelName: "Invalid channel name."
        case .textTooLong: "The message is too long."
        case .temporaryChannel: "Not allowed in a temporary channel."
        case .missingCertificate: "This requires a client certificate."
        case .userName: "Invalid username."
        case .channelFull: "The channel is full."
        case .nestingLimit: "Channel nesting limit reached."
        case .channelCountLimit: "Channel limit reached."
        case .channelListenerLimit, .userListenerLimit: "Listener limit reached."
        default: "Permission denied."
        }
    }
}
