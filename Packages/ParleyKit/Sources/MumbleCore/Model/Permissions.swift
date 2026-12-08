/// What we may do in a channel, as the server tells us (`PermissionQuery`). Values from
/// Mumble's `ChanACL::Perm`; Kick, Ban, Register, SelfRegister and ResetUserContent only
/// count on the root channel.
public struct Permissions: OptionSet, Sendable, Hashable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }

    public static let write = Permissions(rawValue: 0x1)
    public static let traverse = Permissions(rawValue: 0x2)
    public static let enter = Permissions(rawValue: 0x4)
    public static let speak = Permissions(rawValue: 0x8)
    public static let muteDeafen = Permissions(rawValue: 0x10)
    public static let move = Permissions(rawValue: 0x20)
    public static let makeChannel = Permissions(rawValue: 0x40)
    public static let linkChannel = Permissions(rawValue: 0x80)
    public static let whisper = Permissions(rawValue: 0x100)
    public static let textMessage = Permissions(rawValue: 0x200)
    public static let makeTempChannel = Permissions(rawValue: 0x400)
    public static let listen = Permissions(rawValue: 0x800)
    public static let kick = Permissions(rawValue: 0x10000)
    public static let ban = Permissions(rawValue: 0x20000)
    public static let register = Permissions(rawValue: 0x40000)
    public static let selfRegister = Permissions(rawValue: 0x80000)
    public static let resetUserContent = Permissions(rawValue: 0x100000)
}
