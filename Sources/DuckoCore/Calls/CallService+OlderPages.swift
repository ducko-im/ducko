import DuckoXMPP
import Foundation

extension CallService {
    /// Takes the call messages on a page of a chat's older messages, and returns the ids of the calls it told
    /// `onCallChanged` about. None of them rings, and none is called missed for the lack of an ending. Pages come newest
    /// first, so an answer or ending is kept until the page with its proposal comes.
    func settleOlderPage(_ archived: [ArchivedMessage], accountID: UUID) -> [UUID] {
        let arrivals = archived.compactMap { arrival(of: $0, from: .olderHistory, accountID: accountID) }
            .filter { !isForeign($0, accountID: accountID) && !isKnown($0, accountID: accountID) }
        let proposals = Dictionary(arrivals.filter(\.isProposal).map { (key(of: $0, accountID: accountID), $0) }) { first, _ in first }
        var followUps: [CallKey: [CallArrival]] = [:]
        for arrival in arrivals where !arrival.isProposal && !arrival.isRinging {
            let key = key(of: arrival, accountID: accountID)
            if proposals[key] == nil {
                keepStray(arrival, of: key)
            } else {
                followUps[key, default: []].append(arrival)
            }
        }
        for key in proposals.keys {
            followUps[key, default: []] += takeStrays(of: key)
        }
        let losers = settleLosers(among: Array(proposals.values) + followUps.values.joined(), accountID: accountID)
        return proposals.values.sorted { $0.sentAt < $1.sentAt }.compactMap { proposal in
            let key = key(of: proposal, accountID: accountID)
            return settleOlder(proposal, followUps: followUps[key] ?? [], losers: losers[key] ?? [], accountID: accountID)
        }
    }

    private func settleOlder(_ proposal: CallArrival, followUps: [CallArrival], losers: [String], accountID: UUID) -> UUID? {
        guard !followUps.contains(where: \.message.action.isTieBreak) else { return nil }
        receiveProposal(proposal, isSettled: true, lostCallIDs: losers, accountID: accountID)
        guard let index = index(ofCall: proposal.message.id, with: proposal.peer, accountID: accountID) else { return nil }
        let id = calls[index].id
        for followUp in followUps {
            apply(followUp, accountID: accountID)
        }
        // What nobody ended stays without an outcome.
        _ = remove(id, isOver: false)
        return id
    }
}
