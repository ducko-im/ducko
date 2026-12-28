import DuckoXMPP
import Foundation

/// How a live message of a room arrived.
struct RoomArrival {
    let sentTime: Date
    /// Whether it is history the room replays on join.
    let isJoinHistory: Bool
    /// Whether it can count as unread. History does when it is not older than the newest message the room had stored
    /// when the join went out, as `isMissed` compares the two.
    let counts: Bool
    /// The time named by the delay stamp of a trusted party, even where `sentTime` does not go by it. Nil for one that
    /// arrived just now.
    var delayedTime: Date?

    /// When the message was sent as its stamp names it, for comparing it with a stored copy. `sentTime` misses that for
    /// history that goes on after the stream was interrupted.
    var stampedTime: Date {
        delayedTime ?? sentTime
    }
}

/// How a live 1:1 or private message arrived.
struct DirectArrival {
    let sentTime: Date
    /// Whether the account's server kept it while the user was away, and delivered it before the account's archive was
    /// caught up on.
    let isHeld: Bool
    /// The time named by the server's delay stamp. Nil for one that arrived just now.
    var delayedTime: Date?
}

extension ChatService {
    /// When a live 1:1 or private `message` was sent, and whether the account's server held it. Its server stamps a delay
    /// on one it kept, which names when it was sent. Read before the first wait, because catch-up can end meanwhile.
    func directArrival(of message: XMPPMessage, accountID: UUID) -> DirectArrival {
        let delay = delayStamp(of: message, accountID: accountID)
        return DirectArrival(
            sentTime: delay?.sentTime ?? Date(), isHeld: delay != nil && isCatchingUp(on: .account, accountID: accountID),
            delayedTime: delay?.sentTime
        )
    }

    private func delayStamp(of message: XMPPMessage, accountID: UUID) -> DelayStamp? {
        DelayStamp(in: message, accountJID: resolvedAccountJID(for: accountID))
    }

    /// When a live `message` of `room` was sent, and whether it is history the room replays on join. It is join history
    /// when the room stamped it and the room's subject, which ends the history, has not come yet. A room stamps only
    /// the history it replays, so only then does its delay name when the message was sent. Read before the first wait,
    /// because the subject can be handled meanwhile.
    func roomArrival(of message: XMPPMessage, in room: BareJID, accountID: UUID) -> RoomArrival {
        let delay = delayStamp(of: message, accountID: accountID)
        guard let delay, delay.isFromRoom else {
            return RoomArrival(sentTime: delay?.sentTime ?? Date(), isJoinHistory: false, counts: true, delayedTime: delay?.sentTime)
        }
        guard roomService.isReplayingHistory(in: room, accountID: accountID) else {
            return RoomArrival(sentTime: Date(), isJoinHistory: false, counts: true, delayedTime: delay.sentTime)
        }
        let start = roomService.joinHistoryStart(in: room, accountID: accountID)
        return RoomArrival(
            sentTime: delay.sentTime, isJoinHistory: true, counts: isMissed(sentAt: delay.sentTime, since: start, accountID: accountID),
            delayedTime: delay.sentTime
        )
    }
}
