import DuckoXMPP
import Foundation

extension CallService {
    /// Who or what ends a call, which decides what the peer is told.
    enum EndCause {
        case user
        /// A limit passed: nobody answered, or the media did not come or did not come back.
        case limit
        /// Another call rings or runs here.
        case busy
        /// The same person called again.
        case replaced
        /// The call cannot go on with what the peer offers, for the reason to tell it.
        case unusable(CallEndReason)
        /// The peer's side of the session is gone already.
        case sessionOver(finish: CallEndReason.Condition)
        /// The peer knows, or is not to know.
        case silent
    }

    /// The one way out for a call whose outcome is known: the first caller wins, and a later one finds nothing. In one step it
    /// stops the media, takes the call off the table and frees this device for the next one. Nothing waits for the messages it
    /// sends or for the call's record.
    func end(_ id: UUID, outcome: CallOutcome, problem: CallProblem? = nil, cause: EndCause) {
        guard let call = call(id) else { return }
        let farewell = farewell(of: call, cause: cause)
        guard remove(id) != nil else { return }
        send(farewell, of: call)
        let ending = CallEnding(outcome: outcome, problem: problem, length: call.connectedInstant.map { clock.now() - $0 })
        lastEnded = (call.messageID, CallRecord(call, ending: ending))
        onCallChanged?(call, .ended(ending))
    }

    /// Takes a call off the table that this device cannot tell the outcome of. Its record stays open until the archive
    /// tells how it ended.
    func leave(_ id: UUID) {
        guard let call = remove(id, isOver: false) else { return }
        sessions(for: call.accountID)?.end(call.callID)
    }

    // MARK: - What an Ending Sends

    private struct Farewell {
        var terminating: CallEndReason?
        var messages: [CallMessage.Action] = []
    }

    private func farewell(of call: Call, cause: EndCause) -> Farewell {
        switch call.phase {
        case .proposing, .peerRinging:
            switch cause {
            case .silent, .sessionOver: Farewell()
            case .replaced: Farewell(messages: [.retract(CallEndReason(.expired))])
            case .user, .limit, .busy, .unusable: Farewell(messages: [.retract(CallEndReason(.cancel))])
            }
        case .ringingHere, .quiet:
            switch cause {
            case .user: Farewell(messages: [.reject(CallEndReason(.decline))])
            case .busy: Farewell(messages: [.reject(CallEndReason(.busy))])
            case .replaced: Farewell(messages: [.reject(CallEndReason(.expired))])
            case .limit, .unusable, .sessionOver, .silent: Farewell()
            }
        case .placedElsewhere, .undecided:
            Farewell()
        case .connecting, .live:
            farewell(ofAnswered: call, cause: cause)
        }
    }

    private func farewell(ofAnswered call: Call, cause: EndCause) -> Farewell {
        // `finish` tells the archive no more than it needs, so the peer alone learns any other reason.
        switch cause {
        case .silent: Farewell()
        case let .sessionOver(finish): Farewell(messages: [.finish(CallEndReason(finish))])
        case .user, .busy: farewell(ofAnswered: call, reason: CallEndReason(.success), finish: .success, isByUser: true)
        case .limit: farewell(ofAnswered: call, reason: CallEndReason(.connectivityError), finish: .connectivityError)
        case .replaced: farewell(ofAnswered: call, reason: CallEndReason(.expired), finish: .expired)
        case let .unusable(reason): farewell(ofAnswered: call, reason: reason, finish: .connectivityError)
        }
    }

    private func farewell(
        ofAnswered call: Call, reason: CallEndReason, finish: CallEndReason.Condition, isByUser: Bool = false
    ) -> Farewell {
        let finished = CallMessage.Action.finish(CallEndReason(finish))
        guard !hadSession(call) else { return Farewell(terminating: reason, messages: [finished]) }
        // The caller may have chosen the other device, and a message would name the call that one is in.
        guard !call.isAnsweredElsewhereToo else { return Farewell() }
        let refusal: CallMessage.Action = switch call.direction {
        case .outgoing: .retract(CallEndReason(isByUser ? .cancel : finish))
        case .incoming: .reject(CallEndReason(isByUser ? .decline : finish))
        }
        // The session may come at this very moment, and `reason` ends it then.
        return Farewell(terminating: reason, messages: [refusal, finished])
    }

    /// Whether the call has a Jingle session, or had one that is over.
    func hadSession(_ call: Call) -> Bool {
        guard let line, line.callID == call.id else { return false }
        return line.negotiation?.hadSession == true || sessions(for: call.accountID)?.hasSession(call.callID) == true
    }

    private func send(_ farewell: Farewell, of call: Call) {
        let recipient = call.peerDevice.map(JID.full) ?? .bare(call.peer)
        if let sessions = sessions(for: call.accountID) {
            sessions.end(call.callID, terminating: farewell.terminating, telling: recipient, farewell.messages)
        } else {
            for action in farewell.messages {
                let message = CallMessage(id: call.callID, action: action).message(to: recipient, stanzaID: UUID().uuidString)
                startTask { try? await $0.accounts?.send(message, accountID: call.accountID) }
            }
        }
    }

    // MARK: - Endings by the Session

    /// Ends an answered call that cannot go on, by the peer or for `reason`. When another of the user's devices answered as
    /// well, that one has the call.
    func endSession(of id: UUID, reason: CallEndReason?, problem: CallProblem? = nil, cause: EndCause) {
        guard let call = call(id), call.isAnsweredHere else { return }
        if call.isAnsweredElsewhereToo {
            end(id, outcome: .answeredElsewhere, cause: cause)
        } else {
            end(id, outcome: call.connectedAt == nil ? .failed : .answered, problem: problem ?? CallProblem(reason), cause: cause)
        }
    }
}
