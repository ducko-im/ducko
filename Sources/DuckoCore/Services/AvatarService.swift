import DuckoXMPP
import Foundation
import ImageIO
import Logging
import UniformTypeIdentifiers

private let log = Logger(label: "im.ducko.core.avatar")

/// Avatar fetch result containing image data, hash, and MIME type.
public struct AvatarData: Sendable {
    public let data: Data
    public let hash: String
    public let mimeType: String

    public init(data: Data, hash: String, mimeType: String) {
        self.data = data
        self.hash = hash
        self.mimeType = mimeType
    }
}

@MainActor @Observable
public final class AvatarService {
    /// The hash of the photo each account's own vCard held when last read or published. Claims are compared with it.
    var ownAvatarHashByAccount: [UUID: String] = [:]
    /// What each connected account's present connection heard about its own avatar.
    var ownAvatarSessions: [UUID: OwnAvatarSession] = [:]
    /// Accounts whose latest own presence the client did not take for every joined room, as when the stream dropped
    /// meanwhile. Nothing else tells the rooms, so a resume sends it again.
    var accountsWithUnsentRoomPresence: Set<UUID> = []
    private var pendingTasks: [UUID: Task<Void, Never>] = [:]

    private(set) weak var accountService: AccountService?
    private weak var rosterService: RosterService?
    private(set) weak var presenceService: PresenceService?
    private(set) weak var profileService: ProfileService?
    private let store: any PersistenceStore

    public init(store: any PersistenceStore) {
        self.store = store
    }

    // MARK: - Wiring

    func setAccountService(_ service: AccountService) {
        accountService = service
    }

    func setRosterService(_ service: RosterService) {
        rosterService = service
    }

    func setPresenceService(_ service: PresenceService) {
        presenceService = service
    }

    func setProfileService(_ service: ProfileService) {
        profileService = service
    }

    // MARK: - Lifecycle

    /// The account's own avatar hash, or nil when none is published/loaded for it.
    public func ownAvatarHash(for accountID: UUID) -> String? {
        ownAvatarHashByAccount[accountID]
    }

    /// Drops all of one account's avatar state on a requested disconnect, including the own hash a lost connection
    /// keeps.
    func purgeAccount(_ accountID: UUID) {
        clearAvatarState(for: accountID)
        ownAvatarHashByAccount.removeValue(forKey: accountID)
        accountsWithUnsentRoomPresence.remove(accountID)
    }

    /// Clears what a lost connection invalidates. The own vCard's photo hash stays, as a resumed stream's presence
    /// module keeps it, so another device's change is still told apart from it when the resume's vCard read fails.
    func clearAvatarState(for accountID: UUID) {
        ownAvatarSessions.removeValue(forKey: accountID)
    }

    func takePendingTasks() -> [Task<Void, Never>] {
        let tasks = Array(pendingTasks.values)
        pendingTasks.removeAll()
        return tasks
    }

    func startTask(_ work: @escaping @MainActor (AvatarService) async -> Void) {
        let taskID = UUID()
        pendingTasks[taskID] = Task { [weak self] in
            defer { self?.pendingTasks[taskID] = nil }
            guard let self else { return }
            await work(self)
        }
    }

    /// True when the roster content generation for `accountID` is unchanged since `captured` (nil → no roster
    /// service wired, so there is nothing to republish). Peer-avatar handlers capture the generation before
    /// their first await and re-check before each contact write and reload, so a disconnect/purge during the
    /// fetch can't republish a just-cleared account via `RosterService.loadContacts` (which captures its own
    /// fresh generation).
    private func rosterGenerationUnchanged(_ captured: UInt64?, accountID: UUID) -> Bool {
        guard let captured else { return true }
        return rosterService?.contentGeneration(for: accountID) == captured
    }

    #if DEBUG
        /// Test seam: seeds per-account avatar state without a live connection, so per-account isolation and
        /// teardown can be exercised in unit tests.
        func setOwnAvatarHashForTesting(_ hash: String?, accountID: UUID) {
            ownAvatarHashByAccount[accountID] = hash
        }
    #endif

    // MARK: - Event Handling

    /// Handles the contacts' avatars and the read each connection begins with. `receiveAvatarEvent` takes in what other
    /// resources say about the own avatar.
    func handleEvent(_ event: XMPPEvent, accountID: UUID) async {
        switch event {
        case .connected, .streamResumed:
            await readOwnVCardOnConnect(accountID: accountID)
        case let .pepItemsPublished(from, node, items)
            where node == XMPPNamespaces.avatarMetadata:
            await handleAvatarMetadataPublished(from: from, items: items, accountID: accountID)
        case let .vcardAvatarHashReceived(from, hash):
            await handleVCardAvatarHash(from: from, hash: hash, accountID: accountID)
        case .disconnected, .authenticationFailed, .plainSignInRefused,
             .messageReceived, .presenceReceived, .iqReceived,
             .rosterUpdated,
             .presenceUpdated, .presenceSubscriptionRequest,
             .presenceSubscriptionApproved, .presenceSubscriptionRevoked,
             .messageCarbonReceived, .messageCarbonSent,
             .archivedMessagesLoaded,
             .chatStateChanged, .messageAcknowledged, .deliveryReceiptReceived, .chatMarkerReceived,
             .messageCorrected, .messageRetracted, .messageReacted, .messageModerated, .messageError,
             .pepItemsPublished, .pepItemsRetracted,
             .roomJoined, .roomOccupantJoined, .roomOccupantUpdated, .roomOccupantLeft,
             .roomOccupantNickChanged, .roomSubjectChanged,
             .roomInviteReceived, .roomInviteBounced, .roomMessageReceived, .mucPrivateMessageReceived, .roomDestroyed,
             .mucSelfPingFailed, .roomJoinRefused,
             .jingleFileTransferReceived, .jingleFileTransferCompleted,
             .jingleFileTransferFailed, .jingleFileTransferProgress,
             .jingleChecksumReceived, .callSessionChanged,
             .blockListLoaded, .contactBlocked, .contactUnblocked,
             .omemoDeviceListReceived, .omemoEncryptedMessageReceived, .omemoSessionEstablished, .omemoSessionAdvanced, .omemoRecipientsPartial, .omemoSetupChanged,
             .oobIQOfferReceived:
            break
        }
    }

    public enum AvatarServiceError: Error, LocalizedError {
        case notConnected(UUID)
        case pictureTooLarge
        case notAPicture
        case avatarsUnsupported
        case pictureNotInProfile
        case pictureNotRemoved
        case pictureDataKept
        case featuresUnknown

        public var errorDescription: String? {
            switch self {
            case .notConnected: notConnectedDescription
            case .pictureTooLarge:
                "The picture is larger than \(ByteCountFormatter.string(fromByteCount: Int64(AvatarLimits.maxPictureFileBytes), countStyle: .memory))"
            case .notAPicture: "The file is not a picture that can be read"
            case .avatarsUnsupported: "The server cannot share avatars, so the picture was not published"
            case .pictureNotInProfile: "The server did not save the picture in your profile, so some contacts can't see it. Try again."
            case .pictureNotRemoved: "The server kept the picture in your profile, so contacts can still see it"
            case .pictureDataKept: "Your picture was removed, but the server kept a copy of it"
            case .featuresUnknown: featuresUnknownDescription
            }
        }
    }

    // MARK: - Public API

    /// Reads a picture file to publish. A file over the size bound is refused before it is read.
    @concurrent
    public nonisolated static func pictureData(at url: URL) async throws -> Data {
        let isAccessing = url.startAccessingSecurityScopedResource()
        defer {
            if isAccessing { url.stopAccessingSecurityScopedResource() }
        }
        if let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > AvatarLimits.maxPictureFileBytes {
            throw AvatarServiceError.pictureTooLarge
        }
        return try Data(contentsOf: url)
    }

    public func fetchAvatar(for jid: BareJID, accountID: UUID) async -> AvatarData? {
        if let result = await fetchPEPAvatar(for: jid, accountID: accountID) {
            return result
        }
        return await fetchVCardAvatar(for: jid, accountID: accountID)
    }

    // MARK: - Private: PEP Avatar Metadata

    private func handleAvatarMetadataPublished(from: BareJID, items: [PEPItem], accountID: UUID) async {
        let rosterGeneration = rosterService?.contentGeneration(for: accountID)
        guard let account = accountService?.accounts.first(where: { $0.id == accountID }), from != account.jid, let item = items.first else { return }

        guard let info = Self.pngInfo(in: item.payload) else {
            guard let contact = await findContact(jid: from, accountID: accountID) else { return }
            await clearContactAvatar(contact, accountID: accountID, rosterGeneration: rosterGeneration)
            return
        }

        // XEP-0084 requires the <info> id (the image's SHA-1). Without it there is no stable hash to compare or
        // record, so a peer publishing id-less metadata would otherwise force a fetch on every notification.
        // Treat it as malformed and ignore it, consistent with the record-hash-then-suppress model.
        guard let hash = info.attribute("id"), !hash.isEmpty else {
            log.warning("Ignoring PEP avatar metadata without the required info id")
            return
        }
        guard let contact = await findContact(jid: from, accountID: accountID) else { return }

        if contact.avatarHash?.lowercased() == hash.lowercased() { return }

        await fetchAndStoreAvatar(for: contact, hash: hash, accountID: accountID, rosterGeneration: rosterGeneration)
    }

    // MARK: - Private: vCard Avatar Hash

    private func handleVCardAvatarHash(from: JID, hash: String?, accountID: UUID) async {
        guard let account = accountService?.accounts.first(where: { $0.id == accountID }), from.bareJID != account.jid else { return }
        let rosterGeneration = rosterService?.contentGeneration(for: accountID)
        guard let contact = await findContact(jid: from.bareJID, accountID: accountID) else { return }

        guard let hash else {
            if contact.avatarHash != nil {
                await clearContactAvatarIfRemoved(contact, accountID: accountID, rosterGeneration: rosterGeneration)
            }
            return
        }

        if contact.avatarHash?.lowercased() == hash { return }

        guard let client = accountService?.connectedClient(for: accountID), let vcardModule = await client.module(ofType: VCardModule.self) else { return }

        do {
            let vcard = try await vcardModule.fetchVCard(for: from.bareJID, forceRefresh: true)
            guard let photoData = vcard?.photoData else { return }
            // Record the hash without the image (data == nil) for an oversized photo, so the same one isn't
            // re-fetched on every subsequent notification carrying it.
            let data: Data? = photoData.count <= AvatarLimits.maxBytes ? Data(photoData) : nil
            if data == nil { log.warning("Dropping oversized avatar (\(photoData.count) bytes)") }
            await storeContactAvatar(data, hash: hash, for: contact, accountID: accountID, rosterGeneration: rosterGeneration)
        } catch {
            log.warning("Failed to fetch vCard avatar")
            log.debug("The failed vCard avatar fetch was for \(from): \(error.localizedDescription)")
        }
    }

    /// Clears the contact's picture when neither their avatar metadata nor their vCard has one. A client can announce
    /// that they have none while it starts, and a server can do so when only PEP holds the picture. The picture stays
    /// when the check fails or when it was replaced meanwhile.
    private func clearContactAvatarIfRemoved(_ contact: Contact, accountID: UUID, rosterGeneration: UInt64?) async {
        guard let client = accountService?.connectedClient(for: accountID), let pepModule = await client.module(ofType: PEPModule.self), let vcardModule = await client.module(ofType: VCardModule.self) else { return }

        do {
            guard try await !Self.hasPEPAvatar(contact.jid, pepModule: pepModule), try await !Self.hasVCardAvatar(contact.jid, vcardModule: vcardModule) else { return }
        } catch {
            log.warning("Could not check whether a contact removed their avatar")
            log.debug("The failed avatar check was for \(contact.jid): \(error.localizedDescription)")
            return
        }
        guard let current = await findContact(jid: contact.jid, accountID: accountID), current.id == contact.id, current.avatarHash == contact.avatarHash else { return }
        await clearContactAvatar(current, accountID: accountID, rosterGeneration: rosterGeneration)
    }

    private static func hasPEPAvatar(_ jid: BareJID, pepModule: PEPModule) async throws -> Bool {
        do {
            let items = try await pepModule.retrieveItems(node: XMPPNamespaces.avatarMetadata, from: jid, maxItems: 1)
            return items.contains { pngInfo(in: $0.payload) != nil }
        } catch let error as XMPPStanzaError where [.itemNotFound, .serviceUnavailable, .featureNotImplemented].contains(error.condition) {
            return false
        }
    }

    private static func hasVCardAvatar(_ jid: BareJID, vcardModule: VCardModule) async throws -> Bool {
        do {
            return try await vcardModule.fetchVCard(for: jid, forceRefresh: true)?.photoData != nil
        } catch let error as XMPPStanzaError where [.itemNotFound, .serviceUnavailable].contains(error.condition) {
            return false
        }
    }

    private func fetchAndStoreAvatar(for contact: Contact, hash: String?, accountID: UUID, rosterGeneration: UInt64?) async {
        guard let client = accountService?.connectedClient(for: accountID), let pepModule = await client.module(ofType: PEPModule.self) else { return }

        do {
            let items = try await pepModule.retrieveItems(
                node: XMPPNamespaces.avatarData,
                from: contact.jid,
                itemID: hash
            )
            guard let item = items.first, let base64Text = item.payload.textContent else { return }

            // Pre-check the encoded length (base64 expands ~4/3) before decoding; nil data (oversized or
            // undecodable) records only the hash so the payload isn't re-fetched on every notification.
            let data: Data? = base64Text.utf8.count <= AvatarLimits.maxBytes / 3 * 4 + 4
                ? Data(base64Encoded: base64Text, options: .ignoreUnknownCharacters).flatMap { $0.count <= AvatarLimits.maxBytes ? $0 : nil }
                : nil
            await storeContactAvatar(data, hash: hash, for: contact, accountID: accountID, rosterGeneration: rosterGeneration)
        } catch {
            log.warning("Failed to fetch PEP avatar data")
            log.debug("The failed PEP avatar fetch was for \(contact.jid): \(error.localizedDescription)")
        }
    }

    /// Writes a peer's fetched avatar to its contact and republishes the roster, guarded by the roster
    /// `rosterGeneration` captured before the fetch so a disconnect/purge during the await can't resurrect a
    /// torn-down account. `data == nil` (oversized/undecodable payloads) records the new hash and clears any
    /// previously stored bytes — keeping the stale image would pin it, since the recorded hash suppresses
    /// re-fetches. The roster reload runs only when visible avatar state actually changed; a nil `hash` with nil
    /// `data` is a no-op.
    private func storeContactAvatar(_ data: Data?, hash: String?, for contact: Contact, accountID: UUID, rosterGeneration: UInt64?) async {
        guard rosterGenerationUnchanged(rosterGeneration, accountID: accountID) else { return }
        let update: ContactMetadataUpdate
        let shouldReload: Bool
        if let data {
            update = .avatar(hash: hash ?? sha1Hex(Array(data)), data: data)
            shouldReload = true
        } else if let hash {
            update = .avatar(hash: hash, data: nil)
            shouldReload = contact.avatarData != nil
        } else {
            return
        }
        _ = try? await store.updateContactIfExists(contact.id, accountID: accountID, update: update)
        guard shouldReload else { return }
        try? await rosterService?.loadContacts(for: accountID, ifGenerationUnchangedSince: rosterGeneration ?? 0)
    }

    private func fetchPEPAvatar(for jid: BareJID, accountID: UUID) async -> AvatarData? {
        guard let client = accountService?.connectedClient(for: accountID), let pepModule = await client.module(ofType: PEPModule.self) else { return nil }

        do {
            let metaItems = try await pepModule.retrieveItems(
                node: XMPPNamespaces.avatarMetadata,
                from: jid,
                maxItems: 1
            )
            guard let metaItem = metaItems.first,
                  let info = Self.pngInfo(in: metaItem.payload) else { return nil }

            // XEP-0084 requires the <info> id (the image SHA-1). Treat missing/empty as malformed and fall back to
            // vCard rather than returning an avatar under an invalid cache key, matching the notification path.
            guard let hash = info.attribute("id"), !hash.isEmpty else { return nil }
            let mimeType = info.attribute("type") ?? "image/png"

            let dataItems = try await pepModule.retrieveItems(
                node: XMPPNamespaces.avatarData,
                from: jid,
                itemID: hash
            )
            guard let dataItem = dataItems.first,
                  let base64Text = dataItem.payload.textContent,
                  // Pre-check the encoded length (base64 expands ~4/3) before decoding.
                  base64Text.utf8.count <= AvatarLimits.maxBytes / 3 * 4 + 4,
                  let data = Data(base64Encoded: base64Text, options: .ignoreUnknownCharacters),
                  data.count <= AvatarLimits.maxBytes
            else { return nil }

            return AvatarData(data: data, hash: hash, mimeType: mimeType)
        } catch {
            return nil
        }
    }

    private func fetchVCardAvatar(for jid: BareJID, accountID: UUID) async -> AvatarData? {
        guard let client = accountService?.connectedClient(for: accountID), let vcardModule = await client.module(ofType: VCardModule.self) else { return nil }

        do {
            let vcard = try await vcardModule.fetchVCard(for: jid, forceRefresh: true)
            guard let photoData = vcard?.photoData, photoData.count <= AvatarLimits.maxBytes else { return nil }
            let hash = vcard?.photoHash ?? sha1Hex(photoData)
            // The vCard's TYPE is only a hint, which the data overrules (XEP-0153 §5).
            let data = Data(photoData)
            return AvatarData(data: data, hash: hash, mimeType: Self.imageMIMEType(of: data) ?? "image/png")
        } catch {
            return nil
        }
    }

    private func clearContactAvatar(_ contact: Contact, accountID: UUID, rosterGeneration: UInt64?) async {
        // A disconnect/purge during the fetch tore the account down; don't write its contact or republish.
        guard rosterGenerationUnchanged(rosterGeneration, accountID: accountID) else { return }
        _ = try? await store.updateContactIfExists(contact.id, accountID: accountID, update: .avatar(hash: nil, data: nil))
        try? await rosterService?.loadContacts(for: accountID, ifGenerationUnchangedSince: rosterGeneration ?? 0)
    }

    // MARK: - Private: Metadata XML

    /// The `<info>` of the PNG form, whose id names the item in the data node (XEP-0084 §3.1), or the first
    /// `<info>` when a publisher lists no PNG.
    static func pngInfo(in metadata: DuckoXMPP.XMLElement) -> DuckoXMPP.XMLElement? {
        metadata.children(named: "info").first { $0.attribute("type") == "image/png" } ?? metadata.child(named: "info")
    }

    /// The MIME type of the picture in `data`, or nil when it is not a picture ImageIO can read.
    private static func imageMIMEType(of data: Data) -> String? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let type = CGImageSourceGetType(source) else { return nil }
        return UTType(type as String)?.preferredMIMEType
    }

    // MARK: - Private: Contact Lookup

    private func findContact(jid: BareJID, accountID: UUID) async -> Contact? {
        let contacts = await (try? store.fetchContacts(for: accountID)) ?? []
        return contacts.first(where: { $0.jid == jid })
    }
}
