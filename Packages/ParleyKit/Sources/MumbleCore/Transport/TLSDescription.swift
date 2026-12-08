import Network
import Security

/// Readable names for the negotiated TLS version and cipher suite.
enum TLSDescription {
    static func describe(_ metadata: sec_protocol_metadata_t) -> String {
        let version = name(of: sec_protocol_metadata_get_negotiated_tls_protocol_version(metadata))
        let suite = name(of: sec_protocol_metadata_get_negotiated_tls_ciphersuite(metadata))
        return "\(version), \(suite)"
    }

    static func name(of version: tls_protocol_version_t) -> String {
        switch version {
        case .TLSv13: "TLS 1.3"
        case .TLSv12: "TLS 1.2"
        case .TLSv11: "TLS 1.1"
        case .TLSv10: "TLS 1.0"
        default: "TLS (0x\(String(version.rawValue, radix: 16)))"
        }
    }

    static func name(of suite: tls_ciphersuite_t) -> String {
        switch suite {
        case .AES_128_GCM_SHA256: "TLS_AES_128_GCM_SHA256"
        case .AES_256_GCM_SHA384: "TLS_AES_256_GCM_SHA384"
        case .CHACHA20_POLY1305_SHA256: "TLS_CHACHA20_POLY1305_SHA256"
        case .ECDHE_RSA_WITH_AES_128_GCM_SHA256: "ECDHE-RSA-AES128-GCM-SHA256"
        case .ECDHE_RSA_WITH_AES_256_GCM_SHA384: "ECDHE-RSA-AES256-GCM-SHA384"
        case .ECDHE_ECDSA_WITH_AES_128_GCM_SHA256: "ECDHE-ECDSA-AES128-GCM-SHA256"
        case .ECDHE_ECDSA_WITH_AES_256_GCM_SHA384: "ECDHE-ECDSA-AES256-GCM-SHA384"
        case .ECDHE_RSA_WITH_CHACHA20_POLY1305_SHA256: "ECDHE-RSA-CHACHA20-POLY1305"
        case .ECDHE_ECDSA_WITH_CHACHA20_POLY1305_SHA256: "ECDHE-ECDSA-CHACHA20-POLY1305"
        default: "cipher suite 0x\(String(suite.rawValue, radix: 16))"
        }
    }
}
