import DuckoXMPP
import Foundation
import Logging

private let log = Logger(label: "im.ducko.core.calls")

extension CallService {
    /// What an account's connection still has to tell after a reconnect. Until then the lack of an answer means nothing.
    struct OpenQuestions {
        /// Whether the connection was lost, and the next one has yet to tell whether it resumes the session or begins a new
        /// one. What the server had kept for a resumed session can come before that.
        var awaitsSession = false
        /// Whether the catch-up of a new session has not read the account's archive yet.
        var awaitsCatchUp = false
        /// Whether the archive can tell more than the messages held here, for example since a catch-up was cut short.
        var missesArchive = false
        /// The ping after a resume. The server delivers in order, so what it had kept comes before the reply.
        var pingID: String?
        /// Messages about calls that are not known yet, or that the server kept, until the rest is known.
        var heldMessages: [CallArrival] = []

        var isSettled: Bool {
            !awaitsSession && !awaitsCatchUp && pingID == nil
        }

        /// Whether a message that comes in now can be one the server had kept for a resumed session. It need not say so.
        var mayRepeat: Bool {
            awaitsSession || pingID != nil
        }

        /// Holds `arrival` back. Reading an archive can take long, and strangers can write meanwhile. When there is no room
        /// for more, the person who wrote most loses their oldest message, so that nobody pushes out the call of another.
        mutating func hold(_ arrival: CallArrival) {
            heldMessages.append(arrival)
            guard heldMessages.count > CallService.memoryLimit else { return }
            let counts = Dictionary(grouping: heldMessages, by: \.peer).mapValues(\.count)
            let busiest = counts.max { $0.value < $1.value }?.key
            if let index = heldMessages.firstIndex(where: { $0.peer == busiest }) { heldMessages.remove(at: index) }
        }
    }

    /// How far a catch-up read the account's archive.
    enum ArchiveCoverage {
        case complete
        case incomplete
        /// The server keeps none, so nothing more can turn up.
        case noArchive
    }

    // MARK: - Connections

    /// A new session knows none of the Jingle sessions. Calls that consist of messages go on over it, and a call that had
    /// its session goes on without signalling as long as its media flows.
    func sessionStarted(accountID: UUID) {
        var held = openQuestions[accountID]?.heldMessages ?? []
        for index in held.indices {
            held[index].mayHaveGap = true
        }
        openQuestions[accountID] = OpenQuestions(awaitsCatchUp: true, heldMessages: held)
        for call in calls where call.accountID == accountID {
            let isDetached = hadSession(call) && sessions(for: accountID)?.hasSession(call.callID) != true
            if isDetached { line(of: call.id)?.negotiation?.sessionLost() }
            update(call.id) {
                $0.hasGap = true
                $0.isDetached = $0.isDetached || isDetached
            }
        }
    }

    func streamResumed(accountID: UUID) {
        openQuestions[accountID]?.awaitsSession = false
        if engine == nil {
            // Such a host sends nothing by itself, so it cannot tell when the server has delivered what it had kept.
            openQuestions[accountID]?.missesArchive = true
            for call in calls where call.accountID == accountID {
                update(call.id) { $0.hasGap = true }
            }
        } else {
            sendPing(accountID: accountID)
        }
        if let current, current.accountID == accountID {
            restartICEAfterResume(of: current.id)
        }
        settleQuestions(accountID: accountID)
    }

    /// The rest of a catch-up is read only on the next new session.
    func connectionLost(accountID: UUID) {
        var questions = openQuestions[accountID] ?? OpenQuestions()
        questions.missesArchive = questions.missesArchive || questions.awaitsCatchUp
        questions.awaitsCatchUp = false
        questions.pingID = nil
        questions.awaitsSession = true
        openQuestions[accountID] = questions
    }

    private func sendPing(accountID: UUID) {
        var ping = XMPPIQ(type: .get, id: UUID().uuidString)
        ping.element.addChild(DuckoXMPP.XMLElement(name: "ping", namespace: XMPPNamespaces.ping))
        openQuestions[accountID, default: OpenQuestions()].pingID = ping.id
        startTask { [ping] service in
            do {
                try await service.accounts?.send(ping, accountID: accountID)
            } catch {
                // The connection is gone again, and the next one asks anew.
                log.debug("Could not ping after a resume: \(error)")
            }
        }
    }

    func receivePingReply(_ iq: XMPPIQ, accountID: UUID) {
        guard iq.isResult || iq.isError, let id = iq.id, id == openQuestions[accountID]?.pingID else { return }
        openQuestions[accountID]?.pingID = nil
        settleQuestions(accountID: accountID)
    }

    /// Once the connection has told everything, takes up what was held back and settles the calls whose time is up.
    private func settleQuestions(accountID: UUID) {
        if let questions = openQuestions[accountID] {
            guard questions.isSettled else { return }
            openQuestions[accountID] = nil
            settle(questions.heldMessages, isIncomplete: questions.missesArchive, accountID: accountID)
        }
        decideUndecidedCalls(accountID: accountID)
    }

    // MARK: - The Archive

    /// The calls not known here that the messages a catch-up read, or the ones held back, tell about.
    func unknownCalls(in archived: [ArchivedMessage], accountID: UUID) -> Set<CallKey> {
        let arrivals = archived.compactMap { arrival(of: $0, from: .catchUp, accountID: accountID) } + (openQuestions[accountID]?.heldMessages ?? [])
        let unknown = arrivals.filter { !isForeign($0, accountID: accountID) && !isKnown($0, accountID: accountID) }
        return Set(unknown.map { key(of: $0, accountID: accountID) }).filter { !hasEnded($0) }
    }

    /// Takes the call messages a catch-up read from the account's archive, in the archive's order, once it has ended.
    /// `rows` are the messages stored for `unknownCalls(in:accountID:)`. One that tells an outcome settles its call, and one
    /// without stands in for a proposal that is older than what was read.
    func finishCatchUp(with archived: [ArchivedMessage], rows: [ChatMessage] = [], coverage: ArchiveCoverage, accountID: UUID) {
        let isIncomplete = if case .incomplete = coverage { true } else { false }
        if !isIncomplete {
            for call in calls where call.accountID == accountID {
                update(call.id) { $0.hasGap = false }
            }
        }
        openQuestions[accountID]?.awaitsCatchUp = false
        let read = archived.compactMap { arrival(of: $0, from: .catchUp, accountID: accountID) }
        // What was held back came later, and a repeated message changes nothing.
        let told = read + (openQuestions[accountID]?.heldMessages ?? [])
        let arrivals = proposals(in: rows, missingFrom: told, accountID: accountID) + told
        if openQuestions[accountID]?.mayRepeat == true {
            // A stream resumed meanwhile can still tell how these calls went on.
            openQuestions[accountID]?.heldMessages = arrivals
            openQuestions[accountID]?.missesArchive = isIncomplete
            return
        }
        openQuestions[accountID]?.heldMessages = []
        settle(arrivals, isIncomplete: isIncomplete, accountID: accountID)
        if !isIncomplete { ringForWaitingCalls(accountID: accountID) }
        settleQuestions(accountID: accountID)
    }

    /// Takes up the calls an earlier read left open, now that nobody turned out to have answered them.
    private func ringForWaitingCalls(accountID: UUID) {
        for call in calls where call.accountID == accountID && call.waitsForArchive {
            update(call.id) { $0.waitsForArchive = false }
            ringIfWanted(call.id)
        }
    }

    private func proposals(in rows: [ChatMessage], missingFrom told: [CallArrival], accountID: UUID) -> [CallArrival] {
        rows.compactMap { row in
            guard let record = row.call, let proposal = CallArrival(row: row) else { return nil }
            guard record.outcome == nil else {
                for callID in record.callIDs {
                    rememberEnded(CallKey(accountID: accountID, peer: proposal.peer, callID: callID))
                }
                return nil
            }
            let isTold = told.contains { $0.isProposal && $0.peer == proposal.peer && $0.message.id == record.callID }
            return isTold ? nil : proposal
        }
    }

    func arrival(of archived: ArchivedMessage, from source: ArrivalHandling.Source, accountID: UUID) -> CallArrival? {
        let message = archived.forwarded.message
        guard let own = accounts?.address(of: accountID), let sender = message.from else { return nil }
        let isOwn = sender.bareJID == own
        var arrival = CallArrival(message, with: isOwn ? message.to : sender, isOwn: isOwn, sentAt: archived.forwarded.sentTime)
        arrival?.source = source
        arrival?.mayHaveGap = true
        arrival?.serverID = archived.messageID
        return arrival
    }

    /// Takes in `arrivals`, which tell of the past. A known answer or ending counts before proposals are compared, so that a
    /// call which is over neither rings nor ties with another.
    private func settle(_ arrivals: [CallArrival], isIncomplete: Bool, accountID: UUID) {
        let arrivals = arrivals.filter { !isForeign($0, accountID: accountID) }
        let known = arrivals.filter { isKnown($0, accountID: accountID) }
        var unknown = arrivals.filter { !isKnown($0, accountID: accountID) }
        // An answer or ending can have come while its proposal was still unread.
        unknown += unknown.filter(\.isProposal).flatMap { takeStrays(of: key(of: $0, accountID: accountID)) }
        for arrival in known {
            guard let index = index(ofCall: arrival.message.id, with: arrival.peer, accountID: accountID), !calls[index].isAnsweredHere else { continue }
            apply(arrival, accountID: accountID)
        }
        let grouped = Dictionary(grouping: unknown) { key(of: $0, accountID: accountID) }
        let losers = settleLosers(among: unknown, accountID: accountID)
        var settled: Set<CallKey> = []
        for arrival in unknown {
            let key = key(of: arrival, accountID: accountID)
            guard settled.insert(key).inserted else { continue }
            settle(grouped[key] ?? [], of: key, losers: losers[key] ?? [], isIncomplete: isIncomplete)
        }
    }

    func key(of arrival: CallArrival, accountID: UUID) -> CallKey {
        CallKey(accountID: accountID, peer: arrival.peer, callID: arrival.message.id)
    }

    func isKnown(_ arrival: CallArrival, accountID: UUID) -> Bool {
        index(ofCall: arrival.message.id, with: arrival.peer, accountID: accountID) != nil
    }

    /// Settles a call that was not known before, by everything there is about it.
    private func settle(_ arrivals: [CallArrival], of key: CallKey, losers: [String], isIncomplete: Bool) {
        guard !hasEnded(key) else { return }
        guard let proposal = arrivals.first(where: \.isProposal) else {
            // A read that was cut short keeps its start, so the next one brings these messages again.
            guard !isIncomplete else { return }
            for arrival in arrivals {
                keepStray(arrival, of: key)
            }
            rememberEnded(key)
            return
        }
        // The winner's record tells of a call that lost a tie-break.
        guard !arrivals.contains(where: \.message.action.isTieBreak) else { return }
        let isSettled = arrivals.contains { !$0.isProposal && !$0.isRinging }
        // What follows a proposal sent just now comes over the same stream, whatever the archive still holds.
        let hasGap = isIncomplete && (proposal.mayHaveGap || !isRecent(proposal))
        receiveProposal(proposal, isSettled: isSettled, hasGap: hasGap, lostCallIDs: losers, accountID: key.accountID)
        guard isSettled else { return }
        for arrival in arrivals where !arrival.isProposal {
            apply(arrival, accountID: key.accountID)
        }
    }
}
