import DuckoXMPP
import Foundation
import Logging
import struct os.OSAllocatedUnfairLock

private let log = Logger(label: "im.ducko.core.avatar")

extension AvatarService {
    // MARK: - Publishing

    /// Publishes the user's avatar as PNG in PEP (XEP-0084), and in the vCard (XEP-0153) unless the server converts it.
    /// Throws `pictureNotInProfile` when only the vCard did not take it. Contacts who follow PEP have then been told of
    /// the new picture, while presence keeps the hash it had.
    @discardableResult
    public func publishAvatar(imageData: Data, accountID: UUID) async throws -> AvatarData {
        guard imageData.count <= AvatarLimits.maxPictureFileBytes else { throw AvatarServiceError.pictureTooLarge }
        // Contacts show an avatar only once it decodes.
        guard let png = await PNGEncoder.encodeAvatar(imageData) else { throw AvatarServiceError.notAPicture }
        guard let client = accountService?.connectedClient(for: accountID), let pepModule = await client.module(ofType: PEPModule.self), let presenceModule = await client.module(ofType: PresenceModule.self), let discoModule = await client.module(ofType: ServiceDiscoveryModule.self), let vcardModule = await client.module(ofType: VCardModule.self) else {
            throw AvatarServiceError.notConnected(accountID)
        }
        let accountInfo = try await accountInfo(from: discoModule, client: client, accountID: accountID)
        guard accountInfo.supportsPEPPublishing else { throw AvatarServiceError.avatarsUnsupported }
        let mark = presenceModule.ownAvatarMark
        let sessionID = beginPublication(accountID: accountID)
        defer { endPublication(accountID: accountID, sessionID: sessionID) }

        let avatar = AvatarData(data: png.data, hash: sha1Hex(Array(png.data)), mimeType: "image/png")
        let hash = avatar.hash
        let base64String = avatar.data.base64EncodedString()

        var dataPayload = DuckoXMPP.XMLElement(name: "data", namespace: XMPPNamespaces.avatarData)
        dataPayload.addText(base64String)
        let metadata = buildMetadataElement(for: png, hash: hash)
        try await requireConnection(of: client, accountID: accountID) {
            try await pepModule.publishItem(
                node: XMPPNamespaces.avatarData,
                itemID: hash,
                payload: dataPayload
            )
        }
        try await requireConnection(of: client, accountID: accountID) {
            try await pepModule.publishItem(
                node: XMPPNamespaces.avatarMetadata,
                itemID: hash,
                payload: metadata
            )
        }

        // Contacts read the advertised picture from the vCard, so the hash is advertised only once the vCard holds it
        // (XEP-0153 §4.2). Either the server converts the PEP avatar, or the vCard is updated here.
        if !accountInfo.features.contains(XMPPNamespaces.pepVCardConversion) {
            guard try await storeVCardPhoto(avatar, vcardModule: vcardModule, client: client, accountID: accountID) else { throw AvatarServiceError.pictureNotInProfile }
        }
        await advertisePublication(avatar, since: mark, client: client, presenceModule: presenceModule, accountID: accountID)
        return avatar
    }

    /// Removes the user's avatar from PEP, where the account has it, and from the vCard. Contacts are told first, with
    /// empty metadata (XEP-0084 §3.5), since a deleted node has nothing left to announce. The nodes go next, because
    /// servers stamp the last metadata item's id into presence. The vCard loses its photo last. Where the server
    /// leaves that to the client, a removal cut off earlier then still shows the user a picture to remove.
    ///
    /// Throws `pictureNotRemoved` when the vCard kept its photo, and presence then keeps its hash. Throws
    /// `pictureDataKept`, after every step, when only the picture data may have stayed.
    public func removeAvatar(accountID: UUID) async throws {
        guard let client = accountService?.connectedClient(for: accountID),
              let pepModule = await client.module(ofType: PEPModule.self), let presenceModule = await client.module(ofType: PresenceModule.self),
              let discoModule = await client.module(ofType: ServiceDiscoveryModule.self), let vcardModule = await client.module(ofType: VCardModule.self) else {
            throw AvatarServiceError.notConnected(accountID)
        }
        let accountInfo = try await accountInfo(from: discoModule, client: client, accountID: accountID)
        let mark = presenceModule.ownAvatarMark
        let sessionID = beginPublication(accountID: accountID)
        defer { endPublication(accountID: accountID, sessionID: sessionID) }

        var isDataKept = false
        if accountInfo.supportsPEPPublishing {
            let metadata = DuckoXMPP.XMLElement(name: "metadata", namespace: XMPPNamespaces.avatarMetadata)
            try await requireConnection(of: client, accountID: accountID) {
                try await pepModule.publishItem(
                    node: XMPPNamespaces.avatarMetadata,
                    itemID: "current",
                    payload: metadata
                )
            }
            isDataKept = try await !deleteAvatarNode(XMPPNamespaces.avatarData, pepModule: pepModule, client: client, accountID: accountID)
            // A metadata node that stays holds no picture.
            _ = try await deleteAvatarNode(XMPPNamespaces.avatarMetadata, pepModule: pepModule, client: client, accountID: accountID)
        }

        // Contacts read the advertised picture from the vCard, so presence says that there is none only once the vCard
        // has dropped it.
        guard try await storeVCardPhoto(nil, vcardModule: vcardModule, client: client, accountID: accountID) else { throw AvatarServiceError.pictureNotRemoved }
        await advertisePublication(nil, since: mark, client: client, presenceModule: presenceModule, accountID: accountID)
        if isDataKept { throw AvatarServiceError.pictureDataKept }
    }

    /// The features the account's service discovery gave, asked for again when that failed. A lost connection reads as
    /// one rather than as a server that did not answer.
    private func accountInfo(from discoModule: ServiceDiscoveryModule, client: XMPPClient, accountID: UUID) async throws -> ServiceDiscoveryModule.InfoResult {
        let info = await discoModule.accountInfo()
        guard await accountService?.isConnected(through: client, accountID: accountID) == true else {
            throw AvatarServiceError.notConnected(accountID)
        }
        guard let info else { throw AvatarServiceError.featuresUnknown }
        return info
    }

    /// Makes `request`, and throws `notConnected` when the connection is lost by the time it ends, even if the server
    /// had answered it. Otherwise the answer, a refusal and a timeout reach the caller. The error is looked at first,
    /// since a client fails its pending requests before the account stops counting as connected.
    private func requireConnection<T>(of client: XMPPClient, accountID: UUID, for request: () async throws -> T) async throws -> T {
        let result: T
        do {
            result = try await request()
        } catch let error as XMPPClientError where !Self.isRefusal(error) {
            throw AvatarServiceError.notConnected(accountID)
        } catch {
            guard accountService?.connectedClient(for: accountID) === client else { throw AvatarServiceError.notConnected(accountID) }
            throw error
        }
        guard accountService?.connectedClient(for: accountID) === client else { throw AvatarServiceError.notConnected(accountID) }
        return result
    }

    /// Whether `error` is the server's refusal of a request or its silence, rather than a failure of the connection.
    private static func isRefusal(_ error: any Error) -> Bool {
        if case .timeout? = error as? XMPPClientError { return true }
        return error is XMPPStanzaError
    }

    /// Deletes one of the avatar's nodes, and returns whether it is gone.
    private func deleteAvatarNode(_ node: String, pepModule: PEPModule, client: XMPPClient, accountID: UUID) async throws -> Bool {
        do {
            try await requireConnection(of: client, accountID: accountID) { try await pepModule.deleteNode(node) }
            return true
        } catch let error as XMPPStanzaError where error.condition == .itemNotFound {
            return true
        } catch where Self.isRefusal(error) {
            log.warning("The server did not delete \(node)")
            log.debug("The deletion failed: \(error.localizedDescription)")
            return false
        }
    }

    /// Stores the picture in the own vCard, or removes the one it holds when `avatar` is nil. A vCard without a picture
    /// to remove is not written. One that only links to a picture, or whose data is broken, counts as having one.
    /// Returns false when the server refused the read or the write, or left it unanswered.
    private func storeVCardPhoto(_ avatar: AvatarData?, vcardModule: VCardModule, client: XMPPClient, accountID: UUID) async throws -> Bool {
        do {
            let fetched = try await requireConnection(of: client, accountID: accountID) { try await vcardModule.fetchOwnVCard(forceRefresh: true) }
            var vcard = fetched ?? VCardModule.VCard()
            guard avatar != nil || vcard.rawElement?.child(named: "PHOTO") != nil else { return true }
            vcard.photoData = avatar.map { Array($0.data) }
            vcard.photoType = avatar?.mimeType
            vcard.photoHash = avatar?.hash
            let updated = vcard
            try await requireConnection(of: client, accountID: accountID) { try await vcardModule.publishVCard(updated) }
            return true
        } catch where Self.isRefusal(error) {
            log.warning("Failed to update vCard photo")
            log.debug("Failed to update vCard photo: \(error.localizedDescription)")
            return false
        }
    }

    private func buildMetadataElement(for png: PNGEncoder.Image, hash: String) -> DuckoXMPP.XMLElement {
        var metadata = DuckoXMPP.XMLElement(name: "metadata", namespace: XMPPNamespaces.avatarMetadata)
        let info = DuckoXMPP.XMLElement(name: "info", attributes: [
            "id": hash,
            "type": "image/png",
            "bytes": "\(png.data.count)",
            "width": "\(png.width)",
            "height": "\(png.height)"
        ])
        metadata.addChild(info)
        return metadata
    }

    /// Takes over the picture the own vCard now holds, or that it holds none, and tells contacts and rooms. When `mark` is
    /// no longer current, the read that follows the publication tells them what the vCard holds by then.
    private func advertisePublication(_ avatar: AvatarData?, since mark: PresenceModule.OwnAvatarMark, client: XMPPClient, presenceModule: PresenceModule, accountID: UUID) async {
        ownAvatarHashByAccount[accountID] = avatar?.hash
        profileService?.receiveOwnPhoto(avatar?.data, type: avatar?.mimeType, accountID: accountID)
        ownAvatarSessions[accountID]?.publicationTookEffect()
        guard presenceModule.setOwnAvatarHash(avatar?.hash, since: mark) else { return }
        await sendOwnPresence(client: client, presenceModule: presenceModule, accountID: accountID)
    }

    // MARK: - Presence

    /// Sends the account's presence to its contacts and rooms, carrying what `presenceModule` advertises.
    private func sendOwnPresence(client: XMPPClient, presenceModule: PresenceModule, accountID: UUID) async {
        // Cleared before the send, and noted again only when it falls short, so an older send that ends late never
        // clears what a newer one noted.
        accountsWithUnsentRoomPresence.remove(accountID)
        await presenceService?.resendEffectivePresence(accountID: accountID)
        if await !resendPresenceToMUCRooms(client: client, presenceModule: presenceModule, accountID: accountID) {
            accountsWithUnsentRoomPresence.insert(accountID)
        }
    }

    /// Sends directed presence to the joined rooms again, since a server does not pass a changed avatar hash on to them
    /// by itself (XEP-0398 §5.1). Returns whether the client took it for every room still joined. One it took needs no
    /// repeat, because stream management sends it again when its write fails.
    ///
    /// Stops and returns false once the connection ended, so no room gets a presence after a requested disconnect told
    /// it that the account left.
    private func resendPresenceToMUCRooms(client: XMPPClient, presenceModule: PresenceModule, accountID: UUID) async -> Bool {
        guard let mucModule = await client.module(ofType: MUCModule.self) else { return true }
        let show = presenceService?.effectiveShow(for: accountID)
        let status = presenceService?.effectivePresence(for: accountID).message
        for room in mucModule.joinedRoomFullJIDs.map(\.bareJID) {
            guard accountService?.connectedClient(for: accountID) === client else { return false }
            // The room may have been left meanwhile, or have given the user another nickname.
            guard let roomJID = mucModule.joinedRoomFullJIDs.first(where: { $0.bareJID == room }) else { continue }
            let accepted = OSAllocatedUnfairLock(initialState: false)
            try? await presenceModule.sendDirectedPresence(to: roomJID, show: show, status: status) { accepted.withLock { $0 = true } }
            guard accepted.withLock({ $0 }) else { return false }
        }
        return true
    }

    // MARK: - The Account's Other Devices

    /// Takes in what `event` says about the account's own avatar, and starts the read of the own vCard it leads to. What
    /// this device advertises comes from there (XEP-0153 §4.2). Called in event order, ahead of the event's own task,
    /// so a claim always meets the session of the connection it was heard on.
    func receiveAvatarEvent(_ event: XMPPEvent, accountID: UUID) {
        if case .connected = event {
            // A fresh stream joins its rooms anew.
            accountsWithUnsentRoomPresence.remove(accountID)
            ownAvatarSessions[accountID] = OwnAvatarSession()
        } else if case .streamResumed = event {
            ownAvatarSessions[accountID] = OwnAvatarSession()
        } else if case let .disconnected(reason) = event {
            if case .requested = reason { purgeAccount(accountID) } else { clearAvatarState(for: accountID) }
        } else if case let .vcardAvatarHashReceived(from, hash) = event, isOtherOwnResource(from, accountID: accountID) {
            collect(.hash(hash), accountID: accountID)
        } else if case let .pepItemsPublished(from, XMPPNamespaces.avatarMetadata, items) = event, let item = items.first,
                  from == accountService?.accounts.first(where: { $0.id == accountID })?.jid {
            collect(.metadata(Self.pngInfo(in: item.payload)?.attribute("id")?.lowercased()), accountID: accountID)
        } else if case let .presenceUpdated(from, _) = event, isOtherOwnResource(from, accountID: accountID),
                  ownAvatarSessions[accountID]?.startReadForPresence(isAvatarKnown: isOwnAvatarKnown(accountID: accountID)) == true {
            startReadingOwnVCard(.plain, accountID: accountID)
        }
    }

    /// Whether `jid` is another resource of the account, not the one this session is bound to.
    private func isOtherOwnResource(_ jid: JID, accountID: UUID) -> Bool {
        guard case let .full(fullJID) = jid, case let .connected(boundJID)? = accountService?.connectionStates[accountID] else { return false }
        return fullJID.bareJID == boundJID.bareJID && fullJID != boundJID
    }

    private func isOwnAvatarKnown(accountID: UUID) -> Bool {
        accountService?.presenceModule(for: accountID)?.knowsOwnAvatar == true
    }

    private func collect(_ claim: OwnAvatarSession.Claim, accountID: UUID) {
        ownAvatarSessions[accountID]?.collect(claim)
        decideOnClaims(accountID: accountID)
    }

    private func decideOnClaims(accountID: UUID) {
        guard let presenceModule = accountService?.presenceModule(for: accountID), let read = ownAvatarSessions[accountID]?.startReadForClaims(
            isAvatarKnown: presenceModule.knowsOwnAvatar, knownHash: ownAvatarHashByAccount[accountID], mark: presenceModule.ownAvatarMark
        ) else { return }
        startReadingOwnVCard(read, accountID: accountID)
    }

    /// Notes that this device changes its own picture, and returns the session to end the publication on.
    private func beginPublication(accountID: UUID) -> UUID? {
        ownAvatarSessions[accountID]?.beginPublication()
        return ownAvatarSessions[accountID]?.id
    }

    private func endPublication(accountID: UUID, sessionID: UUID?) {
        guard let sessionID, ownAvatarSessions[accountID]?.id == sessionID else { return }
        ownAvatarSessions[accountID]?.endPublication()
        decideOnClaims(accountID: accountID)
    }

    // MARK: - Reading the Own vCard

    /// Reads the own vCard once the connection's initial presence and caps are on the wire, so the server has seen this
    /// resource's caps before any fetch (XEP-0163 §4.3.3).
    func readOwnVCardOnConnect(accountID: UUID) async {
        guard let client = accountService?.connectedClient(for: accountID) else { return }
        await client.awaitInitialPresenceSent()
        guard accountService?.connectedClient(for: accountID) === client, let sessionID = ownAvatarSessions[accountID]?.id,
              ownAvatarSessions[accountID]?.startFirstRead() == true else { return }
        await readOwnVCard(.plain, accountID: accountID, sessionID: sessionID)
    }

    /// Reads in a task of its own, so a server that is slow to answer holds up no event. A reset clears the hash here,
    /// ahead of the task, so it never clears one published since.
    private func startReadingOwnVCard(_ read: OwnAvatarSession.Read, accountID: UUID) {
        guard let sessionID = ownAvatarSessions[accountID]?.id else { return }
        switch read {
        case .plain: break
        case .resetting: accountService?.presenceModule(for: accountID)?.resetOwnAvatarHash()
        }
        startTask { await $0.readOwnVCard(read, accountID: accountID, sessionID: sessionID) }
    }

    /// Reads the own vCard, takes over its photo, and decides on the claims that arrived meanwhile. The work stops once
    /// the session `sessionID` ended.
    private func readOwnVCard(_ read: OwnAvatarSession.Read, accountID: UUID, sessionID: UUID) async {
        guard let client = accountService?.connectedClient(for: accountID), let presenceModule = accountService?.presenceModule(for: accountID),
              let vcardModule = await client.module(ofType: VCardModule.self) else { return }
        func isCurrent() -> Bool {
            !Task.isCancelled && ownAvatarSessions[accountID]?.id == sessionID && accountService?.connectedClient(for: accountID) === client
        }
        guard isCurrent() else { return }

        switch read {
        case .plain:
            break
        case .resetting:
            await sendOwnPresence(client: client, presenceModule: presenceModule, accountID: accountID)
            guard isCurrent() else { return }
        }

        let mark = presenceModule.ownAvatarMark
        let sendsPresence: Bool
        do {
            let vcard = try await vcardModule.fetchOwnVCard(forceRefresh: true)
            guard isCurrent() else { return }
            sendsPresence = receiveOwnVCard(vcard, since: mark, presenceModule: presenceModule, accountID: accountID)
        } catch {
            guard isCurrent() else { return }
            log.warning("Failed to fetch own vCard")
            log.debug("Failed to fetch own vCard: \(error.localizedDescription)")
            ownAvatarSessions[accountID]?.receiveFailure(since: mark)
            sendsPresence = hasUnsentPresence(accountID: accountID)
        }
        if sendsPresence {
            await sendOwnPresence(client: client, presenceModule: presenceModule, accountID: accountID)
            guard isCurrent() else { return }
        }
        ownAvatarSessions[accountID]?.endRead()
        decideOnClaims(accountID: accountID)
    }

    /// Takes over the own vCard as read. The read is dropped, and false returned, when this device changed the picture
    /// meanwhile, or when the last resource without avatar support, which could have changed it, left.
    ///
    /// Otherwise returns whether contacts and rooms need a presence. They do when the own avatar was unknown or has
    /// changed, or when an earlier presence is still unsent. A needless one reaches every room's occupants, since a
    /// room relays each presence.
    private func receiveOwnVCard(_ vcard: VCardModule.VCard?, since mark: PresenceModule.OwnAvatarMark, presenceModule: PresenceModule, accountID: UUID) -> Bool {
        let hash = vcard?.photoHash
        guard ownAvatarSessions[accountID]?.receiveAnswer(hash: hash) == true else { return false }
        let isNews = !presenceModule.knowsOwnAvatar || hash != ownAvatarHashByAccount[accountID]
        // The own avatar stays unknown then, which leads to another read once this one ended.
        guard presenceModule.setOwnAvatarHash(hash, since: mark) else { return false }
        ownAvatarHashByAccount[accountID] = hash
        profileService?.receiveOwnVCard(vcard, accountID: accountID)
        return isNews || hasUnsentPresence(accountID: accountID)
    }

    private func hasUnsentPresence(accountID: UUID) -> Bool {
        presenceService?.hasUnsentPresence(accountID: accountID) == true || accountsWithUnsentRoomPresence.contains(accountID)
    }
}
