import DuckoXMPP
import Foundation

/// Two people who call each other at once get one call. Every device of both reaches the same verdict from the two
/// proposals alone (XEP-0353 §7).
extension CallService {
    /// Whether `call` waits for an answer to a proposal from the other side than `proposal`'s, so that only one can go on.
    func isTied(_ call: Call, with proposal: Call) -> Bool {
        guard call.isWith(proposal.peer, accountID: proposal.accountID), call.direction != proposal.direction else { return false }
        return switch call.phase {
        case .proposing, .peerRinging, .ringingHere, .quiet, .placedElsewhere: true
        case .undecided, .connecting, .live: false
        }
    }

    /// Joins the new `proposal` with `call`, whose place it takes when it wins. Only a device that placed one of the two
    /// says anything.
    func settleTie(between call: Call, and proposal: Call) {
        guard wins(proposal, over: call) else {
            // With one id for both, a message about the loser would end the winner. Past the limit nobody is told, since the
            // proposals can go on forever.
            guard call.callID != proposal.callID, noteLoser(proposal.callID, of: call.id) else { return }
            if call.isWaitingForAnswer {
                let caller = proposal.peerDevice.map(JID.full) ?? .bare(proposal.peer)
                sessions(for: call.accountID)?.end(proposal.callID, telling: caller, [.reject(CallEndReason(.expired), isTieBreak: true)])
            }
            return
        }
        // The user just asked for this call, so the winner needs no ringing.
        let answers = call.isWaitingForAnswer && proposal.peerDevice != nil
        let access = answers ? line(of: call.id)?.access : nil
        if call.callID != proposal.callID {
            let farewells: [CallMessage.Action] = call.isWaitingForAnswer ? [.retract(CallEndReason(.expired), isTieBreak: true)] : []
            sessions(for: call.accountID)?.end(call.callID, telling: .bare(call.peer), farewells)
        }
        if access == nil { closeLine(of: call.id) }
        update(call.id) {
            if $0.callID != proposal.callID { $0.lostCallIDs.append($0.callID) }
            $0.callID = proposal.callID
            $0.direction = proposal.direction
            $0.phase = proposal.phase
            $0.media = proposal.media
            $0.startedAt = proposal.startedAt
            $0.proposedAt = proposal.proposedAt
            $0.peerDevice = proposal.peerDevice
            $0.proposalStanzaID = nil
            $0.serverID = proposal.serverID
            $0.isAnswering = false
            $0.hasGap = proposal.hasGap
            $0.waitsForArchive = proposal.waitsForArchive
        }
        report(.merged, of: call.id)
        if let access {
            answer(call.id, access: access)
        } else {
            startAnswerTimer(of: call.id)
            if proposal.direction == .incoming, !proposal.hasGap { ringIfWanted(call.id) }
        }
    }

    /// Notes on the call `id` that the proposal `callID` lost against it, unless it knows of `Call.lostLimit` others.
    private func noteLoser(_ callID: String, of id: UUID) -> Bool {
        guard let call = call(id), call.lostCallIDs.count < Call.lostLimit else { return false }
        update(id) { $0.lostCallIDs.append(callID) }
        report(.merged, of: id)
        return true
    }

    /// Whether `peer` lost so many tie-breaks against an open call that it may not know them all. What is said of the rest
    /// tells nothing worth keeping.
    func hasManyLosers(with peer: BareJID, accountID: UUID) -> Bool {
        calls.contains { $0.isWith(peer, accountID: accountID) && $0.lostCallIDs.count >= Call.lostLimit }
    }

    /// Ends a call that is open on a device which merely watches. The message can also be about a call that already lost.
    func receiveTieBreak(of callID: String, for call: Call) {
        guard call.callID == callID else { return }
        switch call.phase {
        case .ringingHere, .quiet, .placedElsewhere, .undecided:
            end(call.id, outcome: .cancelled, cause: .silent)
        case .proposing, .peerRinging, .connecting, .live:
            break
        }
    }

    /// Joins each proposal among `arrivals` that lost a tie-break with the call it lost to, and keeps it from beginning a call.
    /// The winner is the other side's proposal made nearest to it, or else an open call from around then. Returns the ids of
    /// those that lost to another one of `arrivals`, by that one. A call takes up to `Call.lostLimit` of them, and nothing
    /// remembers the rest.
    func settleLosers(among arrivals: [CallArrival], accountID: UUID) -> [CallKey: [String]] {
        let lostIDs = Set(arrivals.filter(\.message.action.isTieBreak).map { key(of: $0, accountID: accountID) })
        let proposals = arrivals.filter(\.isProposal)
        var losers: [CallKey: [String]] = [:]
        // The archive and the stream can both tell of one proposal.
        var seen: Set<CallKey> = []
        for loser in proposals where lostIDs.contains(key(of: loser, accountID: accountID)) {
            let loserKey = key(of: loser, accountID: accountID)
            // One that ended here before has a record of its own.
            guard seen.insert(loserKey).inserted, !hasEnded(loserKey) else { continue }
            func distance(_ date: Date) -> Duration {
                .seconds(abs(date.timeIntervalSince(loser.sentAt)))
            }
            let rivals = proposals.filter {
                $0.peer == loser.peer && $0.isOwn != loser.isOwn && distance($0.sentAt) < Self.answerLimit
                    && !lostIDs.contains(key(of: $0, accountID: accountID))
            }
            if let winner = rivals.min(by: { distance($0.sentAt) < distance($1.sentAt) }) {
                let winner = key(of: winner, accountID: accountID)
                guard losers[winner, default: []].count < Call.lostLimit else { continue }
                losers[winner, default: []].append(loser.message.id)
            } else if let winner = calls.first(where: {
                $0.isWith(loser.peer, accountID: accountID) && ($0.direction == .outgoing) != loser.isOwn
                    && distance($0.startedAt) < Self.answerLimit && !$0.has(callID: loser.message.id)
            }) {
                guard noteLoser(loser.message.id, of: winner.id) else { continue }
            }
            rememberEnded(loserKey)
        }
        return losers
    }

    private func wins(_ proposal: Call, over call: Call) -> Bool {
        guard proposal.callID != call.callID else {
            return proposer(of: proposal).utf8.lexicographicallyPrecedes(proposer(of: call).utf8)
        }
        return proposal.callID.utf8.lexicographicallyPrecedes(call.callID.utf8)
    }

    private func proposer(of call: Call) -> String {
        switch call.direction {
        case .incoming: call.peer.description
        case .outgoing: accounts?.address(of: call.accountID)?.description ?? ""
        }
    }
}
