import DuckoXMPP
import Foundation
import Logging

private let log = Logger(label: "im.ducko.core.calls")

extension CallService {
    // MARK: - Ringing

    /// Rings for the call `id` when its caller is a contact, their chat is not muted and the account is not on Do Not
    /// Disturb. While another call rings or runs here, that caller is told that the user is busy instead. In any other case
    /// nobody is told, neither the user nor the caller.
    ///
    /// Whoever calls again has lost the calls they made before, so those end whether or not the new one rings. Nothing
    /// accepts the new one by itself, since the microphone does not open without the user. An archive or a resumed stream can
    /// tell of an earlier call after a later one, and the earlier one then gives way.
    func ringIfWanted(_ id: UUID) {
        guard engine != nil, let call = call(id), call.peerDevice != nil else { return }
        startTask { service in
            guard let accounts = service.accounts else { return }
            let isContact = await accounts.isContact(call.peer, accountID: call.accountID, within: Self.lookupLimit)
            let mayRing = if isContact { await !accounts.isMuted(call.peer, accountID: call.accountID) } else { false }
            // The caller can have given up already, and the calls before are lost all the same. Of two that began at the same
            // time, one that is still here takes the place of the other.
            let isHere = service.call(id) != nil
            for earlier in service.rivals(of: call) where earlier.startedAt < call.startedAt || (isHere && earlier.startedAt == call.startedAt) {
                service.replace(earlier, isContact: isContact)
            }
            guard let call = service.call(id), case .quiet = call.phase else { return }
            guard service.rivals(of: call).isEmpty else {
                service.end(id, outcome: .missed, cause: .silent)
                return
            }
            if mayRing, !accounts.isDoNotDisturb(call.accountID) { service.ring(call) }
        }
    }

    /// The other calls with the caller of `call` that are answered here or wait for that. One that this device still places
    /// is none, since a tie-break decides between the two.
    private func rivals(of call: Call) -> [Call] {
        calls.filter { $0.id != call.id && $0.isWith(call.peer, accountID: call.accountID) && ($0.isAnsweredHere || $0.isWaitingHere) }
    }

    /// Ends `earlier`, since the same person called again. Nobody is told of one that did not ring here. Someone outside the
    /// contact list whom nobody answered yet is not told either, as that would show that this device got the new call.
    private func replace(_ earlier: Call, isContact: Bool) {
        if earlier.isAnsweredHere {
            endSession(of: earlier.id, reason: nil, cause: .replaced)
        } else if earlier.hasGap {
            // Another of the user's devices may have answered it, which the archive has to tell.
            awaitVerdict(on: earlier)
        } else {
            end(earlier.id, outcome: .missed, cause: isContact && earlier.isCurrent ? .replaced : .silent)
        }
    }

    private func ring(_ call: Call) {
        guard current == nil else {
            end(call.id, outcome: .missedWhileOnCall, cause: .busy)
            return
        }
        openLine(for: call.id)
        update(call.id) {
            $0.phase = .ringingHere
            $0.hasRung = true
        }
        line?.relays = lookUpRelays(accountID: call.accountID)
        if let caller = call.peerDevice { sessions(for: call.accountID)?.ring(call.callID, to: caller) }
    }

    // MARK: - Which Way to the Peer

    func lookUpRelays(accountID: UUID) -> Task<CallRelays?, Never> {
        Task { [clock, weak accounts] in
            await clock.bounded(by: Self.lookupLimit) {
                guard let accounts else { return nil }
                do {
                    return try await CallRelays(accounts.services(accountID: accountID))
                } catch {
                    log.debug("Could not ask for relays: \(error)")
                    return nil
                }
            }
        }
    }

    /// Decides how `peer` may be reached. A contact learns the user's address, and so does anyone the user agreed to.
    /// Everyone else gets through to a relay only. The contact list is read last, so that it holds when the call goes out.
    func access(to peer: BareJID, over line: CallLine?, hasConsent: Bool, accountID: UUID) async throws -> CallAccess {
        let relays = await relays(for: line, accountID: accountID)
        let isContact = await accounts?.isContact(peer, accountID: accountID, within: Self.lookupLimit) == true
        if isContact || hasConsent {
            return CallAccess(relays: relays, allowsDirectConnection: true)
        }
        guard let relays else { throw CallError.relaysUnknown }
        guard relays.hasRelay else { throw CallError.directConnectionNeedsConsent }
        return CallAccess(relays: relays, allowsDirectConnection: false)
    }

    /// The relays asked for while the call rang, or asked for now when nobody did or the server did not say.
    private func relays(for line: CallLine?, accountID: UUID) async -> CallRelays? {
        if let relays = await line?.relays?.value { return relays }
        return await lookUpRelays(accountID: accountID).value
    }

    // MARK: - Beginning

    func place(to peer: BareJID, access: CallAccess, accountID: UUID) {
        guard let sessions = sessions(for: accountID) else { return }
        var call = Call(
            id: UUID(), accountID: accountID, peer: peer, callID: newCallID(), direction: .outgoing, phase: .proposing, media: [.audio],
            startedAt: clock.date(), proposedAt: clock.now()
        )
        call.proposalStanzaID = sessions.propose(call.media, id: call.callID, to: peer)
        openLine(for: call.id)
        negotiate(call, access: access)
        begin(call)
        startAnswerTimer(of: call.id)
    }

    /// Answers the call `id` for good and expects its session.
    func answer(_ id: UUID, access: CallAccess) {
        guard let call = call(id), let caller = call.peerDevice, let sessions = sessions(for: call.accountID) else { return }
        openLine(for: id)
        negotiate(call, access: access)
        sessions.proceed(call.callID, to: caller, policy: access.network.candidatePolicy)
        connect(id)
    }

    /// A device of the peer answered the call placed here. The session goes to that one alone.
    func peerAnswered(_ id: UUID, on device: FullJID) {
        guard let line = line(of: id), let access = line.access else { return }
        update(id) { $0.peerDevice = device }
        line.negotiation?.offer(to: device, policy: access.network.candidatePolicy)
        connect(id)
    }

    private func connect(_ id: UUID) {
        stop(.answer, of: id)
        update(id) {
            $0.phase = .connecting
            $0.isAnswering = false
        }
        start(.connect, of: id, until: clock.now() + Self.connectLimit)
        report(.answered, of: id)
    }

    private func negotiate(_ call: Call, access: CallAccess) {
        guard let line = line(of: call.id), let sessions = sessions(for: call.accountID) else { return }
        // A call that lost a tie-break goes on under the other id, with the audio it has.
        line.negotiation?.close()
        line.access = access
        let negotiation = CallNegotiation(
            callID: call.callID, sessions: sessions, media: line.media, sleep: clock.sleep,
            takesTwoVideos: { [weak self] in self?.takesTwoVideos(call.id) == true },
            freshNetwork: { [weak self, weak line] in
                guard let self, let line, let access = await renewedAccess(of: line, accountID: call.accountID) else { return nil }
                line.access = access
                return access.network
            },
            onVideoChange: { [weak self] in self?.videoChanged($0, in: call.id) },
            onFailure: { [weak self] reason in self?.endSession(of: call.id, reason: reason, cause: .unusable(reason)) }
        )
        line.negotiation = negotiation
        negotiation.useNetwork(access.network)
    }
}
