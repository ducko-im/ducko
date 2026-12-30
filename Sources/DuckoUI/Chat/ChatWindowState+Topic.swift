import DuckoCore

extension ChatWindowState {
    /// Whether the room takes a topic from the user, as far as is known. Where it did not say who may change the topic, a
    /// participant may try. Visitors may not, whatever it said, since servers refuse them.
    var canChangeTopic: Bool {
        guard roomMembership == .joined, let accountID = resolvedAccountID else { return false }
        return switch myRoomRole {
        case .moderator, nil: true
        case .participant: environment.chatService.participantsMayChangeTopic(ofRoomJIDString: jidString, accountID: accountID) ?? true
        case .visitor?, RoomRole.none?: false
        }
    }
}
