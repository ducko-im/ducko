import DuckoXMPP
import Foundation

extension CallService {
    /// Counts from when the call was proposed, which can be long ago for one the server kept.
    func startAnswerTimer(of id: UUID) {
        guard let call = call(id) else { return }
        start(.answer, of: id, until: call.proposedAt + Self.answerLimit)
    }

    func passed(_ timer: CallTimer, of id: UUID) {
        guard let call = call(id) else { return }
        switch timer {
        case .answer: answerLimitPassed(for: call)
        case .verdict: decideUndecidedCalls(accountID: call.accountID)
        case .connect:
            guard case .connecting = call.phase else { return }
            endSession(of: id, reason: nil, problem: .connectionLost, cause: .limit)
        case .reconnect:
            guard call.isReconnecting else { return }
            endSession(of: id, reason: nil, problem: .connectionLost, cause: .limit)
        case .recovery:
            restartICEAfterBreak(of: id)
        }
    }

    private func answerLimitPassed(for call: Call) {
        switch call.phase {
        case .proposing, .peerRinging:
            if accounts?.isConnected(call.accountID) == true {
                end(call.id, outcome: .noAnswer, cause: .limit)
            } else {
                end(call.id, outcome: .failed, problem: .connectionLost, cause: .limit)
            }
        case .ringingHere, .quiet, .placedElsewhere:
            awaitVerdict(on: call)
        case .undecided, .connecting, .live:
            break
        }
    }

    /// Takes `call`, which nobody can answer here any more, out of the way until it is known how it ended.
    func awaitVerdict(on call: Call) {
        closeLine(of: call.id)
        sessions(for: call.accountID)?.end(call.callID)
        update(call.id) {
            $0.phase = .undecided
            $0.isAnswering = false
        }
        start(.verdict, of: call.id, until: call.proposedAt + Self.answerLimit + Self.verdictGrace)
    }

    /// Settles the calls whose time is up. An answer or ending may still be on its way, so this waits a little, and until
    /// the account is connected and its connection has told all it had kept.
    func decideUndecidedCalls(accountID: UUID) {
        guard accounts?.isConnected(accountID) == true, openQuestions[accountID] == nil else { return }
        for call in calls where call.accountID == accountID {
            guard case .undecided = call.phase, clock.now() - call.proposedAt >= Self.answerLimit + Self.verdictGrace else { continue }
            giveVerdict(on: call)
        }
    }

    /// Without an answer or an ending nobody answered. When one may have been missed, the archive has to tell.
    func giveVerdict(on call: Call) {
        if call.hasGap {
            leave(call.id)
        } else {
            end(call.id, outcome: call.direction == .incoming ? .missed : .noAnswer, cause: .silent)
        }
    }
}
