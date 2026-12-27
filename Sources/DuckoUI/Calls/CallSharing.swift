import DuckoCore
import Foundation

/// Who shares a screen in a call, as far as it is told to someone who does not see it.
struct CallSharing: Equatable {
    let callID: UUID
    /// What the user shares.
    var own: CallScreenKind?
    var isPeerSharing: Bool
    /// Whether it is told already why the user no longer shares.
    var isEndExplained: Bool

    init(_ call: Call) {
        self.callID = call.id
        self.own = call.screen.flatMap { $0.isOn ? $0.kind : nil }
        self.isPeerSharing = call.peerScreen != nil
        self.isEndExplained = call.screenProblem != nil
    }

    /// What is new since `previous`, in a call with the person named `name`. Nil when nothing is. A `previous` of another call
    /// counts as none.
    func announcement(since previous: CallSharing?, name: String) -> String? {
        let previous = previous.flatMap { $0.callID == callID ? $0 : nil }
        if let own, own != previous?.own {
            return switch own {
            case .display: "You’re sharing your screen"
            case .window: "You’re sharing a window"
            }
        }
        if own == nil, previous?.own != nil, !isEndExplained { return "You stopped sharing" }
        if isPeerSharing != (previous?.isPeerSharing ?? false) {
            return isPeerSharing ? "\(name) is sharing a screen" : "\(name) stopped sharing"
        }
        return nil
    }
}
