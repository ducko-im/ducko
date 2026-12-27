import DuckoXMPP
import Foundation

extension CallService {
    // MARK: - The Line

    func line(of id: UUID) -> CallLine? {
        line?.callID == id ? line : nil
    }

    /// Prepares the media of the call `id`, unless that is done. The audio hardware can take seconds, so it starts while
    /// the call still rings. The microphone stays closed until the call is answered.
    func openLine(for id: UUID) {
        guard let engine, line(of: id) == nil else { return }
        line?.close()
        let line = CallLine(callID: id, media: engine.makeSession())
        self.line = line
        if let microphoneID { line.media.chooseMicrophone(microphoneID) }
        if let speakerID { line.media.chooseSpeaker(speakerID) }
        line.eventTask = Task { [weak self, weak line, events = line.media.events] in
            for await event in events {
                guard let self, let line, self.line === line else { return }
                receive(event, on: line)
            }
        }
    }

    func closeLine(of id: UUID) {
        guard let line = line(of: id) else { return }
        self.line = nil
        line.close()
    }

    // MARK: - Events of the Media

    private func receive(_ event: CallMediaEvent, on line: CallLine) {
        switch event {
        case let .candidateFound(candidate): line.negotiation?.receive(candidate)
        case let .connectionChanged(state): connectionChanged(to: state, on: line)
        case let .audioRunning(isRunning): update(line.callID) { $0.hasAudioTrouble = !isRunning }
        case let .audioDevicesChanged(devices): update(line.callID) { $0.audioDevices = devices }
        case let .speakingWhileMuted(isSpeaking): update(line.callID) { $0.isSpeakingWhileMuted = isSpeaking && $0.isMuted }
        case let .pictureArrived(contentName): line.negotiation?.pictureArrived(in: contentName)
        }
    }

    private func connectionChanged(to state: CallConnectionState, on line: CallLine) {
        guard let call = call(line.callID) else { return }
        switch (call.phase, state) {
        case (.connecting, .connected):
            stop(.connect, of: call.id)
            update(call.id) {
                $0.phase = .live
                $0.connectedAt = clock.date()
                $0.connectedInstant = clock.now()
            }
        case (.live, .connected):
            stop(.reconnect, of: call.id)
            stop(.recovery, of: call.id)
            line.hasRestarted = false
            update(call.id) { $0.isReconnecting = false }
        case (.live, .disconnected):
            pathBroke(for: call)
            if !line.hasRestarted, !isRunning(.recovery, of: call.id) {
                start(.recovery, of: call.id, until: clock.now() + Self.recoveryLimit)
            }
        case (.live, .failed):
            pathBroke(for: call)
            stop(.recovery, of: call.id)
            restartICEAfterBreak(of: call.id)
        case (.live, .connecting), (.connecting, .connecting), (.connecting, .disconnected), (.connecting, .failed),
             (.proposing, _), (.peerRinging, _), (.ringingHere, _), (.quiet, _), (.placedElsewhere, _), (.undecided, _):
            break
        }
    }

    private func pathBroke(for call: Call) {
        guard !call.isReconnecting else { return }
        update(call.id) { $0.isReconnecting = true }
        start(.reconnect, of: call.id, until: clock.now() + Self.reconnectLimit)
    }

    // MARK: - Finding a New Path

    /// Restarts ICE once for each break. While signalling is down, that waits for the resume.
    func restartICEAfterBreak(of id: UUID) {
        guard line(of: id)?.hasRestarted == false else { return }
        restartICE(of: id)
    }

    /// A resume can mean that the network changed, so it is worth another try.
    func restartICEAfterResume(of id: UUID) {
        stop(.recovery, of: id)
        restartICE(of: id)
    }

    private func restartICE(of id: UUID) {
        guard let call = call(id), needsNewPath(id), let line = line(of: id), let access = line.access else { return }
        line.hasRestarted = true
        guard access.hasExpired(at: clock.date()) else {
            line.negotiation?.restartICE()
            return
        }
        startTask { service in
            let access = await service.renewedAccess(of: line, accountID: call.accountID)
            // The path can have come back by itself, and after a new session nothing can replace it.
            guard service.line === line, service.needsNewPath(id) else { return }
            if let access {
                line.access = access
                line.negotiation?.useNetwork(access.network)
            }
            line.negotiation?.restartICE()
        }
    }

    /// Asks the server for relays again once the credentials for those of `line` have expired, and keeps to what was decided
    /// about direct connections. Nil when they still hold, the server does not say, or the call ended meanwhile. The line
    /// takes the result only together with the engine, since nothing asks again once the line has it.
    func renewedAccess(of line: CallLine, accountID: UUID) async -> CallAccess? {
        guard line.access?.hasExpired(at: clock.date()) == true, let relays = await lookUpRelays(accountID: accountID).value,
              self.line === line else { return nil }
        var access = line.access
        access?.renew(with: relays)
        return access
    }

    /// Whether the media path of the call `id` is broken and the peer can be asked for another one.
    private func needsNewPath(_ id: UUID) -> Bool {
        guard let call = call(id) else { return false }
        return call.isReconnecting && !call.isDetached && accounts?.isConnected(call.accountID) == true
    }

    // MARK: - Events of the Session

    /// Hands what happens in a call's session to its negotiation. The end of the session ends the call.
    func receive(_ event: CallSessionEvent, accountID: UUID) {
        switch event {
        case let .offered(callID, device, _):
            guard let call = answeredCall(callID, accountID: accountID), call.peer == device.bareJID else { return }
            // The caller chose this device, so another one that answered as well has no part in the call.
            update(call.id) {
                $0.peerDevice = device
                $0.isAnsweredElsewhereToo = false
            }
            line(of: call.id)?.negotiation?.receive(event)
        case let .accepted(callID, _), let .answered(callID, _, _), let .muteChanged(callID, _, _):
            guard let call = answeredCall(callID, accountID: accountID) else { return }
            line(of: call.id)?.negotiation?.receive(event)
        case let .requested(request):
            guard let call = answeredCall(request.sid, accountID: accountID), let negotiation = line(of: call.id)?.negotiation else {
                // The call ended here meanwhile, which the answer tells.
                sessions(for: accountID)?.accept(request)
                return
            }
            negotiation.receive(event)
        case let .ended(callID, ending):
            guard let call = answeredCall(callID, accountID: accountID) else { return }
            switch ending {
            case let .byPeer(reason): endSession(of: call.id, reason: reason, cause: .sessionOver(finish: .success))
            case let .refused(reason): endSession(of: call.id, reason: reason, cause: .sessionOver(finish: .connectivityError))
            case let .failed(error):
                endSession(of: call.id, reason: nil, problem: .refused(text: error.displayText), cause: .sessionOver(finish: .connectivityError))
            }
        }
    }

    /// Only the current call has a session, and one account can have only one call with an id in it.
    private func answeredCall(_ callID: String, accountID: UUID) -> Call? {
        calls.first { $0.isAnsweredHere && $0.accountID == accountID && $0.callID == callID }
    }
}
