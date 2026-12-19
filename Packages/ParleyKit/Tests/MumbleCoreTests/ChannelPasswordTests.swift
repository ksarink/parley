import Foundation
import MumbleProto
import Testing
@testable import MumbleCore

struct ChannelPasswordTests {
    private func entry(_ group: String, grant: UInt32 = 0, deny: UInt32 = 0, inherited: Bool = false) -> MumbleProto_ACL.ChanACL {
        var entry = MumbleProto_ACL.ChanACL()
        entry.group = group
        entry.grant = grant
        entry.deny = deny
        entry.inherited = inherited
        return entry
    }

    @Test func setsReplacesAndRemovesThePasswordKeepingOtherEntries() throws {
        var acl = MumbleProto_ACL()
        acl.channelID = 7
        acl.inheritAcls = true
        let admins = entry("admin", grant: Permissions.write.rawValue)
        acl.acls = [entry("all", grant: Permissions.enter.rawValue, inherited: true), admins]
        #expect(ChannelPassword.current(in: acl) == nil)

        let withPassword = ChannelPassword.apply("abc123", to: acl)
        #expect(withPassword.channelID == 7)
        #expect(withPassword.inheritAcls)
        #expect(withPassword.acls.count == 3) // inherited entry left out, own entry kept
        #expect(withPassword.acls.first?.group == "admin")
        #expect(ChannelPassword.current(in: withPassword) == "abc123")

        let changed = ChannelPassword.apply("new", to: withPassword)
        #expect(changed.acls.count == 3)
        #expect(ChannelPassword.current(in: changed) == "new")

        let removed = ChannelPassword.apply(nil, to: changed)
        #expect(removed.acls.map(\.group) == ["admin"])
        #expect(ChannelPassword.apply("", to: changed).acls.map(\.group) == ["admin"])
    }

    @Test func keepsChangedGroupsAndDropsPurelyInheritedOnes() {
        var acl = MumbleProto_ACL()
        var inherited = MumbleProto_ACL.ChanGroup()
        inherited.name = "admin"
        inherited.inherited = true
        inherited.inherit = true
        inherited.inheritable = true
        var local = MumbleProto_ACL.ChanGroup()
        local.name = "team"
        local.add = [3, 4]
        acl.groups = [inherited, local]
        #expect(ChannelPassword.apply("x", to: acl).groups.map(\.name) == ["team"])
    }

    @Test func describesAddresses() {
        let ipv4 = Data([0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xFF, 0xFF, 192, 168, 1, 20])
        #expect(UserStatistics.describeAddress(ipv4) == "192.168.1.20")
        let ipv6 = Data([0x20, 0x01, 0x0D, 0xB8] + [UInt8](repeating: 0, count: 11) + [1])
        #expect(UserStatistics.describeAddress(ipv6) == "2001:db8:0:0:0:0:0:1")
        #expect(UserStatistics.describeAddress(Data([1, 2])) == nil)
    }

    @Test func convertsVoiceBandwidthFromBytesToBits() {
        var message = MumbleProto_UserStats()
        message.bandwidth = 16_000  // bytes per second, as the server sends it
        #expect(UserStatistics(message).bandwidth == 128_000)
        message.bandwidth = .max
        #expect(UserStatistics(message).bandwidth == .max)
    }

    @Test func permissionQueryFlushClearsKnownPermissions() {
        var model = ServerModel()
        var query = MumbleProto_PermissionQuery()
        query.channelID = 3
        query.permissions = Permissions([.enter, .write]).rawValue
        model.apply(query)
        #expect(model.can(.write, in: 3))
        #expect(!model.can(.kick, in: 3))
        #expect(!model.can(.write, in: 4)) // unknown counts as no

        var flush = MumbleProto_PermissionQuery()
        flush.flush = true
        flush.channelID = 0
        flush.permissions = Permissions.enter.rawValue
        model.apply(flush)
        #expect(model.permissions == [0: .enter])
    }
}
