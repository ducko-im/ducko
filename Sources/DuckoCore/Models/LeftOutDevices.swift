/// Who cannot read an encrypted message although it was for them: the people with a device the user has yet to decide
/// about, or with no device at all.
public struct LeftOutDevices: Sendable, Equatable {
    /// The contact, a room's member, or the user, whose own other devices get a copy of each message.
    public struct Person: Sendable, Equatable {
        public let jid: String
        /// Empty for someone who lists no device.
        public let undecidedDeviceIDs: [UInt32]
        /// Whether the message went out to another device of theirs. This Mac counts as one of the user's.
        public let hasApprovedDevice: Bool

        public init(jid: String, undecidedDeviceIDs: [UInt32], hasApprovedDevice: Bool) {
            self.jid = jid
            self.undecidedDeviceIDs = undecidedDeviceIDs
            self.hasApprovedDevice = hasApprovedDevice
        }
    }

    /// Someone whose devices are all refused is not among them, since that was the user's choice.
    public let people: [Person]

    public var isEmpty: Bool {
        people.isEmpty
    }

    public init(people: [Person]) {
        self.people = people
    }
}
