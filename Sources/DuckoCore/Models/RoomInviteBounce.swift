import DuckoXMPP

/// An invitation to a room that came back undelivered.
public struct RoomInviteBounce: Sendable {
    public let room: BareJID
    public let invitee: BareJID
    public let error: XMPPStanzaError

    public init(room: BareJID, invitee: BareJID, error: XMPPStanzaError) {
        self.room = room
        self.invitee = invitee
        self.error = error
    }

    /// Who could not be invited where, and why, on one line.
    public var displayText: String {
        "\(invitee) could not be invited to \(room)" + (error.displayText.collapsedToOneLine.map { ": \($0)" } ?? "")
    }
}
