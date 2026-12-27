import DuckoXMPP
import Logging

private let log = Logger(label: "im.ducko.core.calls")

/// New credentials for ICE, from either side.
extension CallNegotiation {
    /// Decides what new credentials mean: the answer to an own restart that the peer agreed to, the late answer to one that was
    /// given up, or a restart of the peer. When both sides restart at once, the initiator's wins.
    func take(_ credentials: JingleICETransport.Credentials, from request: JingleChangeRequest, updates: [JingleTransportUpdate]) async {
        if restart?.isAccepted == true {
            sessions.accept(request)
            await completeRestart(with: credentials)
            await add(updates)
        } else if mayGetLateAnswer, updates.contains(where: { !$0.transport.candidates.isEmpty }) {
            // Taken for a restart it would be answered, which the peer would take for a restart in turn.
            mayGetLateAnswer = false
            replace([credentials])
            sessions.accept(request)
        } else if restart != nil, role == .initiator {
            sessions.refuse(request, with: .tieBreak)
        } else {
            guard await rollBackRestart() else { return }
            await answerRestart(with: credentials, request: request)
            await add(updates)
        }
    }

    private func answerRestart(with credentials: JingleICETransport.Credentials, request: JingleChangeRequest) async {
        await setAdditionAside()
        guard !isClosed, let agreement else { return }
        do {
            do {
                try await media.apply(offer: agreement.remoteOffer().restarted(with: credentials).sdp(accepted: agreement.acceptedBundle))
            } catch {
                guard !isClosed else { return }
                log.debug("The engine refused a restart of ICE: \(error), sid: \(callID)")
                sessions.refuse(request, with: .unsupported)
                return
            }
            guard !isClosed else { return }
            // Only now, since new servers ask for new credentials as well, with the next description this side makes.
            await renewNetwork()
            guard !isClosed else { return }
            let sdp = try await media.makeAnswer()
            guard !isClosed else { return }
            let answer = try JingleCallDescription(answer: sdp, to: agreement.remoteOffer())
            replace(agreement.remote.credentials)
            try self.agreement?.restart(local: answer.ownCredentials(), remote: credentials)
            owesAnswer = true
            sessions.accept(request)
        } catch {
            fail(error)
        }
    }

    private func renewNetwork() async {
        guard let network = await freshNetwork(), !isClosed else { return }
        await use(network)
    }

    func requestRestart() async {
        guard agreement?.allowsRestart == true, restart == nil, !owesAnswer else { return }
        await setAdditionAside()
        guard !isClosed, let agreement else { return }
        do {
            let sdp = try await media.makeOffer(restartingICE: true)
            guard !isClosed else { return }
            let offer = try JingleCallDescription(offer: sdp, author: role)
            let local = try agreement.local.restarted(with: offer.ownCredentials())
            let updates = local.contents.filter { agreement.names.contains($0.name) }.map { JingleTransportUpdate(for: $0, candidates: []) }
            guard let requestID = sessions.restartICE(updates, of: callID) else {
                try await media.rollBack()
                return
            }
            restart = Restart(requestID: requestID, local: local)
        } catch {
            fail(error)
        }
    }

    func settleRestart(_ requestID: String, as outcome: JingleRequestOutcome) async {
        guard let restart, restart.requestID == requestID else { return }
        switch outcome {
        case .accepted:
            mayGetLateAnswer = false
            self.restart?.deadline = Task { [weak self, sleep] in
                guard await (try? sleep(Self.answerLimit)) != nil else { return }
                self?.enqueue { [weak self] in await self?.giveUpRestart(requestID) }
            }
            self.restart?.heldCandidates = []
            for update in restart.heldCandidates {
                sessions.sendCandidates(update, of: callID)
            }
        case .refused:
            _ = await rollBackRestart()
        case .unanswered:
            await giveUpRestart(requestID)
        }
    }

    private func completeRestart(with credentials: JingleICETransport.Credentials) async {
        guard let agreement, let restart else { return }
        do {
            var next = agreement
            try next.restart(local: restart.local.ownCredentials(), remote: credentials)
            try await media.apply(answer: next.remoteAnswer())
            guard !isClosed else { return }
            restart.deadline?.cancel()
            self.restart = nil
            replace(agreement.remote.credentials)
            self.agreement = next
        } catch {
            guard !isClosed else { return }
            log.debug("The engine refused the answer to a restart of ICE: \(error), sid: \(callID)")
            replace([credentials])
            _ = await rollBackRestart()
        }
    }

    private func giveUpRestart(_ requestID: String) async {
        guard restart?.requestID == requestID else { return }
        log.debug("The peer did not complete a restart of ICE, sid: \(callID)")
        mayGetLateAnswer = true
        _ = await rollBackRestart()
    }

    /// Withdraws the own restart, if there is one. Returns whether the call goes on.
    private func rollBackRestart() async -> Bool {
        guard let restart else { return true }
        restart.deadline?.cancel()
        self.restart = nil
        do {
            try await media.rollBack()
        } catch {
            fail(error)
        }
        return !isClosed
    }
}
