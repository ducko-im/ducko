import DuckoCore
import Foundation
import Logging

private let log = Logger(label: "im.ducko.ui.chatwindow")

/// Holding what waits for the user's decisions about devices, and carrying it out once they have decided.
extension ChatWindowState {
    var ownJID: String? {
        environment.accountService.accounts.first { $0.id == resolvedAccountID }?.jid.description
    }

    private func countsAsEncrypted(_ action: DeviceApproval.Action) -> Bool {
        action.changedMessage.map(countsAsEncrypted) ?? (liveConversation?.encryptionEnabled == true)
    }

    /// What the bar above the message field asks about, while the chat or the message a change is for counts as encrypted.
    var shownDeviceApproval: DeviceApproval? {
        deviceApproval.flatMap { countsAsEncrypted($0.action) ? $0 : nil }
    }

    /// Whether closing the fingerprint sheet sends the held message.
    var sendsOnFingerprintSheetClose: Bool {
        shownDeviceApproval.map { $0.isDecided && $0.sendsMessage } ?? false
    }

    /// The rows of `approval` by owner, in the order the devices came in.
    func deviceGroups(of approval: DeviceApproval) -> [DeviceApproval.Group] {
        let owners = approval.rows.map(\.device).groupedByOwner().map(\.jid)
        return owners.map { jid in
            let rows = approval.rows.filter { $0.device.peerJID == jid }
            guard approval.contactJID != nil else { return roomDeviceGroup(of: jid, rows: rows) }
            let isOwn = jid == approval.ownJID
            let owner = isOwn ? "Your" : "\(displayName)'s"
            let heading = isOwn ? "Your Other Devices" : "\(owner) Devices"
            return DeviceApproval.Group(id: jid, owner: owner, heading: owners.count > 1 ? heading : nil, rows: rows)
        }
    }

    /// The name of the room's member `jid`: as the participant list shows one who is in the room, else the contact's, else
    /// the address.
    func memberName(_ jid: String) -> String {
        guard let accountID = resolvedAccountID else { return jid }
        let participant = environment.chatService.participants(forRoomJIDString: jidString, accountID: accountID)
            .first { $0.jidString == jid }
        return participant?.nickname.collapsedToOneLine ?? environment.rosterService.knownContactName(jidString: jid, accountID: accountID) ?? jid
    }

    // MARK: - Holding

    /// A send or a change on its way, encrypted or not.
    struct EncryptedAction {
        /// Its place among the tab's actions.
        fileprivate let number: Int
        /// How many decisions the tab had counted when it started.
        fileprivate let decisionCount: Int
    }

    /// Starts a send or a change, which ends what is held. Call it in the same step as the user's request, and pass what
    /// it returns to `holdForDecisions` when the action is refused.
    func beginEncryptedAction() -> EncryptedAction {
        endDeviceApproval()
        encryptedActionCount += 1
        return EncryptedAction(number: encryptedActionCount, decisionCount: decidedOwners.count)
    }

    /// The devices whose decision an action that `error` refused waits for, or nil when no decision changes the refusal.
    /// None are named when the user refused all of the contact's devices.
    func devicesToDecide(refusedBy error: any Error) -> UndecidedDevices? {
        switch error {
        case let ChatService.ChatServiceError.undecidedDevices(_, devices): devices
        case let ChatService.ChatServiceError.omemoNoTrustedDevices(contact) where !isGroupchat:
            UndecidedDevices(devices: [], hasApprovedDevice: false, isFirstDecision: false, readerJIDs: [contact.description])
        default: nil
        }
    }

    /// Holds `action`, which started as `started` and was refused with `error`, in place of what an earlier action holds.
    /// Returns false when the user has to be told of the refusal instead: when no decision changes it, and when a later
    /// action holds something by now, which an earlier one must not replace. Nothing may follow a true in the action but its
    /// end, since what it holds can be repeated right away.
    func holdForDecisions(_ action: DeviceApproval.Action, refusedWith error: any Error, startedAs started: EncryptedAction) async -> Bool {
        guard let devices = devicesToDecide(refusedBy: error), let accountID = resolvedAccountID, let conversation, let ownJID else { return false }
        // The refusal goes by the chat as it is stored, and the bar by the loaded one. `ducko` can have switched encryption
        // on since it was loaded.
        try? await environment.chatService.loadConversations(for: accountID)
        // Nothing is left to hold in a closed tab, for an edit that was closed or replaced since, and for a file that the user
        // stopped or removed. A room that put the user out says so.
        guard !isClosed else { return true }
        if case let .edit(_, session) = action, session != editSession { return true }
        if case let .upload(id) = action, !wantsUpload(id: id) { return true }
        guard !hasLeftRoom else { return true }
        if let deviceApproval, deviceApproval.actionNumber > started.number { return false }
        let concerned = devices.readerJIDs.union(devices.devices.map(\.peerJID))
        let approval = DeviceApproval(
            action, number: started.number, for: devices, contactJID: isGroupchat ? nil : conversation.jid.description, ownJID: ownJID,
            isOutdated: decidedOwners[started.decisionCount...].contains(where: concerned.contains)
        )
        deviceApproval = approval
        followRoom(of: approval.id)
        finishApproval()
        return true
    }

    /// Drops what is held without carrying it out.
    func endDeviceApproval() {
        deviceApproval = nil
    }

    /// Ends what the closed tab holds, and keeps an action still on its way from being held when it is refused. Call it
    /// wherever a tab's state is given up.
    func close() {
        isClosed = true
        endDeviceApproval()
        isShowingDeviceFingerprints = false
    }

    /// Whether the user is out of the room for good. A room that is not joined after a reconnect can still be joined
    /// again: any room until the bookmark list settles, since it can have an auto-join bookmark, and later only one that
    /// rejoins on connect. A Leave turns that rejoin off first.
    private var hasLeftRoom: Bool {
        switch roomMembership {
        case nil, .joining, .joined: false
        case .notJoined: isBookmarkListSettled && liveConversation?.rejoinsOnConnect != true
        case .removed, .destroyed, .refused: true
        }
    }

    /// Drops the hold `id` once the user has left its room.
    private func followRoom(of id: DeviceApproval.ID) {
        guard isGroupchat else { return }
        Task { [weak self] in
            let changes = Observations<Bool, Never>.untilFinished { [weak self] in
                guard let self, deviceApproval?.id == id else { return .finish }
                return .next(hasLeftRoom)
            }
            for await hasLeft in changes where hasLeft {
                guard let self, deviceApproval?.id == id else { return }
                endDeviceApproval()
            }
        }
    }

    // MARK: - Deciding

    /// Stores the user's decision about the devices of `rows`. An approval holds for the key the row shows, and a
    /// refusal for the device. The rows follow the stored decision, as they do one made elsewhere.
    func decide(_ isApproved: Bool, about rows: [DeviceApproval.Row]) async {
        for row in rows {
            guard let failure = await storeDecision(isApproved, about: row.device) else { continue }
            deviceApproval?.noteFailure(failure.problem, of: failure.device)
            leftOutReview?.noteFailure(failure.problem, of: failure.device)
        }
    }

    /// Stores the user's decision about `device`, an approval under its fingerprint. Returns why that failed, if it did,
    /// and the device with the key it is known by, which differs from the one shown when that is why.
    func storeDecision(_ isApproved: Bool, about device: OMEMODeviceInfo) async -> (problem: String, device: OMEMODeviceInfo)? {
        guard let accountID = resolvedAccountID else { return nil }
        let omemoService = environment.omemoService
        do {
            if isApproved {
                try await omemoService.trustDevice(
                    accountID: accountID, peerJID: device.peerJID, deviceID: device.deviceID, fingerprint: device.fingerprint
                )
            } else {
                try await omemoService.untrustDevice(accountID: accountID, peerJID: device.peerJID, deviceID: device.deviceID)
            }
            return nil
        } catch {
            log.warning("A device's trust could not be changed")
            log.debug("Changing the trust of device \(device.deviceID) failed with: \(error)")
            let known = await omemoService.deviceInfoList(for: device.peerJID, accountID: accountID)
                .first { $0.id == device.id && !$0.fingerprint.isEmpty }
            return (error.localizedDescription, known ?? device)
        }
    }

    /// Takes over a decision the app stored, whether it was made in this tab, in another one, or by a session reset.
    func noteTrustDecision(accountID: UUID, peerJID: String, deviceID: UInt32, isApproved: Bool) {
        // In a room, anyone can be a member.
        guard accountID == resolvedAccountID, isGroupchat || peerJID == conversation?.jid.description || peerJID == ownJID else { return }
        decidedOwners.append(peerJID)
        deviceApproval?.noteDecision(isApproved, aboutDevice: deviceID, of: peerJID)
        leftOutReview?.noteDecision(isApproved, aboutDevice: deviceID, of: peerJID)
        endFinishedLeftOutReview()
        finishApproval()
    }

    // MARK: - Releasing

    /// Carries out what is held once the user has decided, also while it can only fail, as without a connection or while
    /// the room isn't joined again yet after a reconnect. The action then says why, and nothing goes out later by
    /// itself. Call it after each decision, when something is held, and when a fingerprint sheet closes.
    func finishApproval() {
        guard let deviceApproval, canRelease(deviceApproval.id) else { return }
        Task { await repeatHeldAction(of: deviceApproval.id) }
    }

    /// Whether the tab still holds `id`, the user has decided, and no fingerprint sheet is open in the window, where a
    /// decision can still be changed.
    private func canRelease(_ id: DeviceApproval.ID) -> Bool {
        guard let deviceApproval, deviceApproval.id == id else { return false }
        return deviceApproval.isReady && !(isFingerprintSheetOpen?() ?? isShowingDeviceFingerprints)
    }

    /// Repeats the action of the hold `id` by its normal path, where the rules for a send decide again.
    private func repeatHeldAction(of id: DeviceApproval.ID) async {
        guard let accountID = resolvedAccountID, let conversation, let action = deviceApproval?.action else { return }
        // Read while the hold stands, so whatever happens meanwhile can still end it.
        var stored: (conversation: Conversation, message: ChatMessage?)?
        var readError: (any Error)?
        do {
            stored = try await environment.chatService.storedForHeldAction(
                changing: action.changedMessage, in: conversation, accountID: accountID
            )
        } catch {
            readError = error
        }

        // From here to the start of the action nothing is waited for, so the hold is carried out once and as it was checked.
        guard canRelease(id) else { return }
        endDeviceApproval()
        // Without a look at the stored chat, the action could go out in the clear.
        if let readError {
            lastSendError = readError.localizedDescription
            return
        }
        guard let stored else { return }
        switch action {
        case .composer:
            guard !trimmedDraft.isEmpty || !pendingAttachments.isEmpty else { return }
            submit(trimmedDraft)
        case .edit:
            if let joiningRoomProblem {
                editError = joiningRoomProblem
            } else {
                await saveEdit()
            }
        case let .reaction(emoji, message, acceptsUnencrypted):
            // On another device, the user can have added or removed the emoji since, which the toggle would undo.
            guard let stored = stored.message, stored.hasOwnReaction(emoji) == message.hasOwnReaction(emoji) else { return }
            await toggleReaction(emoji, on: message, acceptsUnencrypted: acceptsUnencrypted)
        case let .retraction(message):
            guard stored.message?.isRetracted != true else { return }
            await retractMessage(message)
        case let .upload(id):
            // The user can have pressed Retry again before this was held, and then Stop.
            guard wantsUpload(id: id) else { return }
            await retryTransfer(id: id)
        }
    }
}
