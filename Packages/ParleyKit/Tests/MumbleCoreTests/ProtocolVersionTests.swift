import MumbleProto
import Testing
@testable import MumbleCore

struct ProtocolVersionTests {
    @Test func v2EncodingMatchesUpstream() {
        // Upstream: major << 48 | minor << 32 | patch << 16
        #expect(ProtocolVersion(1, 5, 735).v2 == 0x0001_0005_02DF_0000)
        #expect(ProtocolVersion(v2: 0x0001_0005_02DF_0000) == ProtocolVersion(1, 5, 735))
    }

    @Test func v1EncodingMatchesUpstream() {
        #expect(ProtocolVersion(1, 4, 287).v1 == 0x0001_04FF) // patch saturates at 255
        #expect(ProtocolVersion(1, 3, 4).v1 == 0x0001_0304)
        #expect(ProtocolVersion(v1: 0x0001_0304) == ProtocolVersion(1, 3, 4))
    }

    @Test func protobufVoiceCutoff() {
        #expect(!ProtocolVersion(1, 4, 287).usesProtobufVoice)
        #expect(ProtocolVersion(1, 5, 0).usesProtobufVoice)
        #expect(ProtocolVersion(1, 6, 0).usesProtobufVoice)
    }

    @Test func messageTypeIDsMatchProtoOrder() {
        #expect(MessageType.version.rawValue == 0)
        #expect(MessageType.cryptSetup.rawValue == 15)
        #expect(MessageType.pluginDataTransmission.rawValue == 26)
        #expect(MessageType.allCases.count == 27)
    }

    @Test func generatedProtobufRoundTrips() throws {
        var version = MumbleProto_Version()
        version.versionV1 = ProtocolVersion.client.v1
        version.versionV2 = ProtocolVersion.client.v2
        version.release = "Parley"
        let decoded = try MumbleProto_Version(serializedBytes: try version.serializedBytes() as [UInt8])
        #expect(decoded == version)
    }
}
