import DuckoXMPP
import Foundation

public extension CallService {
    // MARK: - Placing and Answering

    /// Calls `peerJIDString`, or answers when that person's own call waits here. Nothing reaches the peer or the chat before it
    /// is certain that the call can go out. Only a waiting call that cannot be answered for want of the microphone ends, as in
    /// `accept(_:allowsDirectConnection:)`.
    ///
    /// `callID` is the waiting call the user saw. When that one is gone by the time it can be answered, this throws and calls
    /// nobody. Without `callID`, that holds for the call that waited as this began.
    ///
    /// `allowsDirectConnection` is the user's consent to show someone outside the contact list their address in this one call,
    /// which `CallError.directConnectionNeedsConsent` asks for.
    func startCall(with peerJIDString: String, accountID: UUID, answering callID: UUID? = nil, allowsDirectConnection: Bool = false) async throws {
        guard let engine, let accounts else { throw CallError.unavailable }
        guard let peer = BareJID.parse(peerJIDString), peer != accounts.address(of: accountID), !accounts.isRoom(peer, accountID: accountID) else {
            throw CallError.invalidJID(peerJIDString)
        }
        try requireFreeLine(for: peer, accountID: accountID, whileDisconnected: .notConnected)
        guard placing == nil else { throw CallError.anotherCall }
        let waitingID = try callToAnswer(callID, of: peer, accountID: accountID)?.id
        placing = (peer, accountID)
        defer { placing = nil }
        guard await engine.requestMicrophoneAccess() else {
            if let waitingID { endWithoutMicrophone(waitingID) }
            throw CallError.microphoneNotAllowed
        }
        let line = current?.isWith(peer, accountID: accountID) == true ? line : nil
        let access = try await access(to: peer, over: line, hasConsent: allowsDirectConnection, accountID: accountID)
        try requireFreeLine(for: peer, accountID: accountID, whileDisconnected: .notConnected)
        if let call = try callToAnswer(waitingID, of: peer, accountID: accountID) {
            answer(call.id, access: access)
        } else {
            place(to: peer, access: access, accountID: accountID)
        }
    }

    /// Accepts the call `id` that rings here, or that waits here quietly. `allowsDirectConnection` is as in
    /// `startCall(with:accountID:answering:allowsDirectConnection:)`.
    func accept(_ id: UUID, allowsDirectConnection: Bool = false) async throws {
        guard let engine else { throw CallError.unavailable }
        guard let call = call(id), call.isAnswerable else { throw CallError.notRinging }
        try requireFreeLine(for: call.peer, accountID: call.accountID, whileDisconnected: .reconnecting)
        update(id) { $0.isAnswering = true }
        defer { update(id) { $0.isAnswering = false } }
        guard await engine.requestMicrophoneAccess() else {
            endWithoutMicrophone(id)
            throw CallError.microphoneNotAllowed
        }
        let access = try await access(to: call.peer, over: line(of: id), hasConsent: allowsDirectConnection, accountID: call.accountID)
        guard self.call(id)?.isWaitingHere == true else { throw CallError.notRinging }
        try requireFreeLine(for: call.peer, accountID: call.accountID, whileDisconnected: .reconnecting)
        answer(id, access: access)
    }

    /// Ends the call `id`, which the user wanted to answer, unless it stopped waiting for them meanwhile.
    private func endWithoutMicrophone(_ id: UUID) {
        guard call(id)?.isWaitingHere == true else { return }
        end(id, outcome: .failed, problem: .microphoneNotAllowed, cause: .user)
    }

    /// Whether a call with `peer` can begin now: the account is connected, and no other call rings or runs here. A call of
    /// the same person that rings here is answered instead.
    private func requireFreeLine(for peer: BareJID, accountID: UUID, whileDisconnected error: CallError) throws {
        guard accounts?.isConnected(accountID) == true else { throw error }
        guard let current else { return }
        guard case .ringingHere = current.phase, current.isWith(peer, accountID: accountID) else { throw CallError.anotherCall }
    }

    /// The call of `jidString` that waits here for the user, ringing or not.
    func waitingCall(of jidString: String, accountID: UUID) -> Call? {
        BareJID.parse(jidString).flatMap { answerableCall(of: $0, accountID: accountID) }
    }

    private func answerableCall(of peer: BareJID, accountID: UUID) -> Call? {
        let waiting = calls.filter { $0.isWith(peer, accountID: accountID) && $0.isAnswerable }
        return waiting.last(where: \.isCurrent) ?? waiting.last
    }

    /// The call of `peer` to answer, or `nil` when there is none and they can be called. Throws when it is not `callID` any
    /// more, or when it is being answered already.
    private func callToAnswer(_ callID: UUID?, of peer: BareJID, accountID: UUID) throws -> Call? {
        let call = answerableCall(of: peer, accountID: accountID)
        guard callID == nil || call?.id == callID else { throw CallError.notRinging }
        guard call != nil || current == nil else { throw CallError.anotherCall }
        return call
    }

    // MARK: - Ending

    /// Declines the call `id`. A host without an engine can decline a call it merely lists, but only while connected.
    func decline(_ id: UUID) throws {
        guard let call = call(id), call.isWaitingHere else { throw CallError.notRinging }
        guard engine != nil || accounts?.isConnected(call.accountID) == true else { throw CallError.notConnected }
        end(id, outcome: .declined, cause: .user)
    }

    /// Hangs up, cancels or declines the call `id`. Does nothing for one the user placed on another device, or one that waits to
    /// learn how it ended. It works without a connection, and the other side learns of it later then.
    func hangUp(_ id: UUID) {
        guard let call = call(id) else { return }
        switch call.phase {
        case .proposing, .peerRinging:
            end(id, outcome: .cancelled, cause: .user)
        case .ringingHere, .quiet:
            end(id, outcome: .declined, cause: .user)
        case .connecting:
            end(id, outcome: call.isAnsweredElsewhereToo ? .answeredElsewhere : .cancelled, cause: .user)
        case .live:
            end(id, outcome: .answered, cause: .user)
        case .placedElsewhere, .undecided:
            break
        }
    }

    // MARK: - Audio

    func setMuted(_ isMuted: Bool) {
        guard let line else { return }
        line.media.setMuted(isMuted)
        update(line.callID) {
            $0.isMuted = isMuted
            $0.isSpeakingWhileMuted = false
        }
    }

    /// Takes the microphone with the id of a `CallAudioDevice`, or the system's choice with `nil`, for this call and later
    /// ones.
    func chooseMicrophone(_ id: String?) {
        preferences.microphoneID = id
        line?.media.chooseMicrophone(id)
    }

    func chooseSpeaker(_ id: String?) {
        preferences.speakerID = id
        line?.media.chooseSpeaker(id)
    }
}
