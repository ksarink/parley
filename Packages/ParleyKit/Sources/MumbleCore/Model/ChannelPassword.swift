import MumbleProto

/// A channel password as desktop Mumble makes one: an ACL that denies everyone entering,
/// speaking, whispering and writing, and grants it to the group `#<password>`, i.e. to
/// everyone who has the password as an access token.
public enum ChannelPassword {
    static let deniedToAll: UInt32 = Permissions([.enter, .speak, .whisper, .textMessage]).rawValue
    static let grantedToToken: UInt32 = Permissions([.traverse, .enter, .speak, .whisper, .textMessage]).rawValue

    /// The password in a channel's ACL (as the server sends it on a query), if it has one.
    public static func current(in acl: MumbleProto_ACL) -> String? {
        acl.acls.first { isTokenGrant($0) && !$0.inherited }.map { String($0.group.dropFirst()) }
    }

    /// The ACL to send back to set the password, or to remove it with `nil` or "". Keeps the
    /// channel's own entries and groups; only the password entries are replaced.
    public static func apply(_ password: String?, to acl: MumbleProto_ACL) -> MumbleProto_ACL {
        var result = MumbleProto_ACL()
        result.channelID = acl.channelID
        result.inheritAcls = acl.inheritAcls
        // Inherited groups that this channel doesn't change are left out (as desktop Mumble does).
        result.groups = acl.groups.filter { group in
            !(group.inherited && group.inherit && group.inheritable && group.add.isEmpty && group.remove.isEmpty)
        }
        result.acls = acl.acls.filter { !$0.inherited && !isTokenGrant($0) && !isPasswordDenial($0) }
        if let password, !password.isEmpty {
            var deny = MumbleProto_ACL.ChanACL()
            deny.inherited = false // the protocol's default is true
            deny.applyHere = true
            deny.applySubs = true
            deny.group = "all"
            deny.deny = deniedToAll
            var grant = MumbleProto_ACL.ChanACL()
            grant.inherited = false // the protocol's default is true
            grant.applyHere = true
            grant.applySubs = true
            grant.group = "#\(password)"
            grant.grant = grantedToToken
            result.acls += [deny, grant]
        }
        return result
    }

    private static func isTokenGrant(_ entry: MumbleProto_ACL.ChanACL) -> Bool {
        entry.hasGroup && entry.group.hasPrefix("#") && entry.group.count > 1 && entry.grant & Permissions.enter.rawValue != 0
    }

    private static func isPasswordDenial(_ entry: MumbleProto_ACL.ChanACL) -> Bool {
        entry.hasGroup && entry.group == "all" && entry.deny == deniedToAll && entry.grant == 0
    }
}
