import DuckoXMPP
import Foundation

public extension ChatService {
    /// Whether the room lets its participants change the topic, and not only its moderators (XEP-0045 §8.1), as it said when
    /// the user joined. Nil when it did not say.
    func participantsMayChangeTopic(ofRoomJIDString jidString: String, accountID: UUID) -> Bool? {
        guard let room = BareJID.parse(jidString),
              let form = featureSource.knownRoomInfo(room, accountID: accountID)?.form(ofType: XMPPNamespaces.mucRoomInfo) else { return nil }
        // Prosody says no with a field that has no value, which counts as off.
        return form.map { RoomConfigField(from: $0, position: 0) }.first { $0.option == .changesubject }?.isOn
    }
}
