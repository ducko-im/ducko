import DuckoXMPP
import Foundation
import Logging

private let log = Logger(label: "im.ducko.core.calls")

/// A message about a call, whichever way it came.
struct CallArrival {
    let message: CallMessage
    /// The other side, whoever sent the message.
    let peer: BareJID
    /// The device that sent it, if the message names one.
    let device: FullJID?
    /// Whether the user sent it, from this or another device.
    let isOwn: Bool
    let sentAt: Date
    var source = ArrivalHandling.Source.live
    /// The id the account's archive gave the message.
    var serverID: String?
    /// Whether what followed it may be missing, since it comes from an archive, the server kept it for later, or the session
    /// it came in is over.
    var mayHaveGap = false

    /// Nil when `message` is not about a call.
    init?(_ message: XMPPMessage, with peer: JID?, isOwn: Bool, sentAt: Date) {
        guard let peer, let callMessage = CallMessage(message) else { return nil }
        self.message = callMessage
        self.peer = peer.bareJID
        self.device = if case let .full(device) = message.from { device } else { nil }
        self.isOwn = isOwn
        self.sentAt = sentAt
    }

    /// The proposal of the call that `row` stands for, which nothing but the row may tell of any more. Nil when `row` stands
    /// for none.
    init?(row: ChatMessage) {
        guard let call = row.call, let peer = BareJID.parse(row.fromJID) else { return nil }
        let media = call.media.map { media in
            switch media {
            case .audio: JingleMedia.audio
            case .video: JingleMedia.video
            }
        }
        self.message = CallMessage(id: call.callID, action: .propose(media))
        self.peer = peer
        self.device = nil
        self.isOwn = row.isOutgoing
        self.sentAt = row.timestamp
        self.source = .catchUp
        self.mayHaveGap = true
    }

    var isProposal: Bool {
        if case .propose = message.action { true } else { false }
    }

    var isRinging: Bool {
        if case .ringing = message.action { true } else { false }
    }
}

extension CallService {
    // MARK: - Events

    /// Takes every event of an account in the order they arrive, ahead of the event's own task, since the order decides who
    /// is in which call.
    func receiveCallEvent(_ event: XMPPEvent, accountID: UUID) {
        switch event {
        case .connected:
            sessionStarted(accountID: accountID)
        case .streamResumed:
            streamResumed(accountID: accountID)
        case .disconnected:
            connectionLost(accountID: accountID)
        case let .messageReceived(message):
            let delay = DelayStamp(in: message, accountJID: accounts?.address(of: accountID), receivedAt: clock.date())
            guard var arrival = CallArrival(message, with: message.from, isOwn: false, sentAt: delay?.sentTime ?? clock.date()) else { return }
            arrival.mayHaveGap = delay != nil
            arrival.serverID = accounts?.archiveID(of: message, accountID: accountID)
            receive(arrival, accountID: accountID)
        case let .messageCarbonReceived(forwarded):
            receiveCarbon(of: forwarded, isOwn: false, accountID: accountID)
        case let .messageCarbonSent(forwarded):
            receiveCarbon(of: forwarded, isOwn: true, accountID: accountID)
        case let .messageError(messageID, from, error):
            proposalBounced(messageID, from: from, error: error, accountID: accountID)
        case let .callSessionChanged(event):
            receive(event, accountID: accountID)
        case let .iqReceived(iq):
            receivePingReply(iq, accountID: accountID)
        case .authenticationFailed, .plainSignInRefused,
             .presenceReceived, .rosterUpdated,
             .presenceUpdated, .presenceSubscriptionRequest, .presenceSubscriptionApproved, .presenceSubscriptionRevoked,
             .archivedMessagesLoaded, .chatStateChanged, .messageAcknowledged, .deliveryReceiptReceived, .chatMarkerReceived,
             .messageCorrected, .messageRetracted, .messageReacted, .messageModerated,
             .roomJoined, .roomOccupantJoined, .roomOccupantUpdated, .roomOccupantLeft,
             .roomOccupantNickChanged, .roomSubjectChanged,
             .roomInviteReceived, .roomInviteBounced, .roomMessageReceived, .mucPrivateMessageReceived, .roomDestroyed,
             .mucSelfPingFailed, .roomJoinRefused,
             .jingleFileTransferReceived, .jingleFileTransferCompleted,
             .jingleFileTransferFailed, .jingleFileTransferProgress, .jingleChecksumReceived,
             .pepItemsPublished, .pepItemsRetracted, .vcardAvatarHashReceived,
             .blockListLoaded, .contactBlocked, .contactUnblocked,
             .omemoDeviceListReceived, .omemoEncryptedMessageReceived, .omemoSessionEstablished, .omemoSessionAdvanced, .omemoRecipientsPartial, .omemoSetupChanged,
             .oobIQOfferReceived:
            break
        }
    }

    private func receiveCarbon(of forwarded: ForwardedMessage, isOwn: Bool, accountID: UUID) {
        let message = forwarded.message
        let sentAt = carbonTime(forwarded, accountID: accountID)
        guard var arrival = CallArrival(message, with: isOwn ? message.to : message.from, isOwn: isOwn, sentAt: sentAt) else { return }
        arrival.serverID = accounts?.archiveID(of: message, accountID: accountID)
        receive(arrival, accountID: accountID)
    }

    /// When a carbon was sent. The clock of the server that made it counts only while carbons it had kept can arrive, so that a
    /// wrong one makes no call look long over.
    private func carbonTime(_ forwarded: ForwardedMessage, accountID: UUID) -> Date {
        openQuestions[accountID] == nil ? clock.date() : forwarded.sentTime
    }

    /// Whether a message is none about a call between two people: one from a room, or one of the user to themselves.
    func isForeign(_ arrival: CallArrival, accountID: UUID) -> Bool {
        guard let accounts, let own = accounts.address(of: accountID) else { return true }
        return arrival.peer == own || accounts.isRoom(arrival.peer, accountID: accountID)
    }

    private func receive(_ arrival: CallArrival, accountID: UUID) {
        guard !isForeign(arrival, accountID: accountID) else { return }
        if let questions = openQuestions[accountID], !questions.isSettled,
           index(ofCall: arrival.message.id, with: arrival.peer, accountID: accountID) == nil {
            // Only a proposal sent just now can ring yet. The rest may belong to a call the archive or the stream tells more about.
            let isFollowUp = questions.heldMessages.contains { $0.peer == arrival.peer && $0.message.id == arrival.message.id }
            guard arrival.isProposal, !arrival.mayHaveGap, !questions.mayRepeat, isRecent(arrival), !isFollowUp else {
                openQuestions[accountID]?.hold(arrival)
                return
            }
        }
        apply(arrival, accountID: accountID)
    }

    /// Whether a call proposed with `arrival` may still wait for its answer.
    func isRecent(_ arrival: CallArrival) -> Bool {
        clock.now() - clock.instant(of: arrival.sentAt) < Self.answerLimit
    }

    // MARK: - Messages

    func apply(_ arrival: CallArrival, accountID: UUID) {
        let index = index(ofCall: arrival.message.id, with: arrival.peer, accountID: accountID)
        if arrival.isProposal {
            receiveProposal(arrival, accountID: accountID)
            return
        }
        guard let index else {
            // Its proposal may still turn up, and must not ring then.
            if !arrival.isRinging, !(arrival.message.action.isTieBreak && hasManyLosers(with: arrival.peer, accountID: accountID)) {
                let key = CallKey(accountID: accountID, peer: arrival.peer, callID: arrival.message.id)
                if !hasEnded(key) { keepStray(arrival, of: key) }
                rememberEnded(key)
            }
            return
        }
        let call = calls[index]
        if arrival.message.action.isTieBreak {
            receiveTieBreak(of: arrival.message.id, for: call)
            return
        }
        switch arrival.message.action {
        case .propose: break
        case .ringing: receiveRinging(from: arrival, for: call)
        case .proceed: receiveProceed(from: arrival, for: call)
        case let .reject(reason, _): receiveReject(reason, from: arrival, for: call)
        case .retract: receiveRetract(from: arrival, for: call)
        case .finish: receiveFinish(from: arrival, for: call)
        }
    }

    /// Takes a proposal for a call that is not known yet. `isSettled` tells that an answer or ending of it is known and
    /// follows, so it neither rings nor counts as a proposal to compare. With `hasGap`, that may be missing. The proposals
    /// `lostCallIDs` are known to have lost against it.
    func receiveProposal(_ arrival: CallArrival, isSettled: Bool = false, hasGap: Bool = false, lostCallIDs: [String] = [], accountID: UUID) {
        guard case let .propose(media) = arrival.message.action else { return }
        let callID = arrival.message.id
        guard !hasEnded(CallKey(accountID: accountID, peer: arrival.peer, callID: callID)) else { return }
        var call = Call(
            id: UUID(), accountID: accountID, peer: arrival.peer, callID: callID, direction: arrival.isOwn ? .outgoing : .incoming,
            phase: arrival.isOwn ? .placedElsewhere : .quiet, media: media, startedAt: arrival.sentAt, proposedAt: clock.instant(of: arrival.sentAt)
        )
        call.peerDevice = arrival.isOwn ? nil : arrival.device
        call.hasGap = hasGap
        call.waitsForArchive = hasGap
        call.lostCallIDs = lostCallIDs
        call.serverID = arrival.serverID
        call.source = arrival.source
        let isOld = !isRecent(arrival)
        if let known = index(ofCall: callID, with: arrival.peer, accountID: accountID) {
            // Both sides can pick the same id, and then only the direction tells the proposals apart.
            guard !isOld, calls[known].callID == callID, isTied(calls[known], with: call) else { return }
            settleTie(between: calls[known], and: call)
            return
        }
        if !isSettled, !isOld, let other = calls.first(where: { isTied($0, with: call) }) {
            settleTie(between: other, and: call)
            return
        }
        begin(call)
        if isOld, !isSettled {
            giveVerdict(on: call)
        } else {
            startAnswerTimer(of: call.id)
            if !isSettled, !hasGap { ringIfWanted(call.id) }
        }
    }

    private func receiveRinging(from arrival: CallArrival, for call: Call) {
        guard !arrival.isOwn, case .proposing = call.phase else { return }
        update(call.id) { $0.phase = .peerRinging }
    }

    private func receiveProceed(from arrival: CallArrival, for call: Call) {
        switch (call.direction, arrival.isOwn) {
        case (.outgoing, false):
            switch call.phase {
            case .proposing, .peerRinging:
                guard let device = arrival.device else { return }
                peerAnswered(call.id, on: device)
            case .placedElsewhere, .undecided:
                end(call.id, outcome: .answeredElsewhere, cause: .silent)
            case .connecting, .live:
                noteOtherDevice(of: arrival, for: call)
            case .ringingHere, .quiet:
                break
            }
        case (.incoming, true):
            switch call.phase {
            case .ringingHere, .quiet, .undecided:
                end(call.id, outcome: .answeredElsewhere, cause: .silent)
            case .connecting:
                // From when the caller chose this device, the other one has no part in the call.
                guard !hadSession(call) else { return }
                update(call.id) { $0.isAnsweredElsewhereToo = true }
            case .proposing, .peerRinging, .placedElsewhere, .live:
                break
            }
        case (.outgoing, true), (.incoming, false):
            break
        }
    }

    private func receiveReject(_ reason: CallEndReason?, from arrival: CallArrival, for call: Call) {
        switch (call.direction, arrival.isOwn) {
        case (.outgoing, false):
            switch call.phase {
            case .proposing, .peerRinging, .placedElsewhere, .undecided:
                let waited = clock.instant(of: arrival.sentAt) - call.proposedAt
                end(call.id, outcome: Self.outcome(ofPeersReject: reason, after: waited), cause: .silent)
            case .connecting where arrival.device == call.peerDevice:
                endSession(of: call.id, reason: reason, cause: .silent)
            case .connecting, .live:
                noteOtherDevice(of: arrival, for: call)
            case .ringingHere, .quiet:
                break
            }
        case (.incoming, true):
            switch call.phase {
            case .ringingHere, .quiet, .undecided:
                end(call.id, outcome: Self.outcome(ofOwnReject: reason), cause: .silent)
            case .proposing, .peerRinging, .placedElsewhere, .connecting, .live:
                break
            }
        case (.outgoing, true), (.incoming, false):
            break
        }
    }

    /// Notes that a device of the peer that is not in the answered `call` tells of it as well.
    private func noteOtherDevice(of arrival: CallArrival, for call: Call) {
        guard arrival.device != call.peerDevice else { return }
        update(call.id) { $0.hasOtherPeerDevice = true }
    }

    private static func outcome(ofPeersReject reason: CallEndReason?, after waited: Duration) -> CallOutcome {
        guard let reason else { return waited >= unansweredRejection ? .noAnswer : .declined }
        return switch reason.condition {
        case .busy: .busy
        // Their device got a newer call from the user, and nobody answered this one.
        case .expired: .noAnswer
        case .alternativeSession, .cancel, .connectivityError, .decline, .failedApplication, .failedTransport, .generalError, .gone,
             .incompatibleParameters, .mediaError, .securityError, .success, .timeout, .unsupportedApplications, .unsupportedTransports:
            .declined
        }
    }

    /// Another device of the user's that is in a call rejects by itself, and so does one that got a newer call of the same
    /// person, whether or not that one rings there.
    private static func outcome(ofOwnReject reason: CallEndReason?) -> CallOutcome {
        switch reason?.condition {
        case .busy, .expired: .missed
        case .alternativeSession, .cancel, .connectivityError, .decline, .failedApplication, .failedTransport, .generalError, .gone,
             .incompatibleParameters, .mediaError, .securityError, .success, .timeout, .unsupportedApplications, .unsupportedTransports, nil:
            .declinedElsewhere
        }
    }

    private func receiveRetract(from arrival: CallArrival, for call: Call) {
        switch (call.direction, arrival.isOwn) {
        case (.incoming, false):
            switch call.phase {
            case .ringingHere, .quiet, .undecided:
                end(call.id, outcome: .missed, cause: .silent)
            case .connecting where !hadSession(call):
                endSession(of: call.id, reason: nil, cause: .silent)
            case .proposing, .peerRinging, .placedElsewhere, .connecting, .live:
                break
            }
        case (.outgoing, true):
            switch call.phase {
            case .placedElsewhere, .undecided:
                let waited = clock.instant(of: arrival.sentAt) - call.proposedAt
                end(call.id, outcome: waited >= Self.answerLimit ? .noAnswer : .cancelled, cause: .silent)
            case .proposing, .peerRinging, .ringingHere, .quiet, .connecting, .live:
                break
            }
        case (.incoming, true), (.outgoing, false):
            break
        }
    }

    /// `finish` comes after every other ending, so it matters only when that got lost.
    private func receiveFinish(from arrival: CallArrival, for call: Call) {
        switch call.phase {
        case .connecting, .live:
            // After a new session of the peer, a running call's goodbye comes from another device than the call was made with. A
            // device that merely gives up on the call, since another one answered it first, says the same.
            guard !arrival.isOwn, arrival.device == call.peerDevice || (call.phase == .live && !call.hasOtherPeerDevice) else { return }
            endSession(of: call.id, reason: nil, cause: hadSession(call) ? .sessionOver(finish: .success) : .silent)
        case .ringingHere, .quiet, .placedElsewhere, .undecided:
            end(call.id, outcome: .answeredElsewhere, cause: .silent)
        case .proposing, .peerRinging:
            break
        }
    }

    // MARK: - Bounces

    private func proposalBounced(_ messageID: String?, from: JID, error: XMPPStanzaError, accountID: UUID) {
        guard let messageID, let call = calls.first(where: { $0.proposalStanzaID == messageID }),
              call.isWith(from.bareJID, accountID: accountID), call.isWaitingForAnswer else { return }
        log.debug("A call's proposal bounced: \(error.condition.rawValue)")
        end(call.id, outcome: .failed, problem: .refused(text: error.displayText), cause: .silent)
    }
}
