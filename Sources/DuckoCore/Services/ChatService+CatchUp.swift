import DuckoXMPP
import Foundation
import Logging

private let log = Logger(label: "im.ducko.core.chat")

extension ChatService {
    /// Where catch-up starts reading the archives: after the newest message stored in any of the account's chats, and
    /// for each room after the newest one stored there. It is earlier where `moveCatchUpStart` moved it back before a send
    /// that may be lost. Nil where nothing is stored.
    struct CatchUpStart {
        var chats: Date?
        var rooms: [UUID: Date] = [:]

        /// For each archive, the older of this start and `other`, so what a catch-up cut short did not read is read
        /// again. An archive only one of them starts somewhere starts there.
        func keepingOlder(_ other: CatchUpStart) -> CatchUpStart {
            CatchUpStart(chats: [chats, other.chats].compactMap(\.self).min(), rooms: rooms.merging(other.rooms) { min($0, $1) })
        }
    }

    /// An archive a catch-up reads.
    enum ArchiveID: Hashable {
        /// The account's own, which holds every chat but the rooms.
        case account
        /// That of the room with this conversation.
        case room(UUID)
    }

    /// How far an account's catch-up got on one connection.
    struct CatchUpProgress {
        enum ArchiveState {
            /// Until the task that reads it gets to it. That task also ends this when it cannot read the archive.
            case waiting
            case reading
            /// It was read to its end when `isRead`, and otherwise as far as it could be.
            case ended(isRead: Bool)
        }

        /// Tells the connection apart from earlier ones.
        let id = UUID()
        /// How far the catch-up on each archive got. A room put off until its join has no state, and neither has one that
        /// was stored after the catch-up looked which rooms there are.
        var archives: [ArchiveID: ArchiveState] = [:]
        /// Whether the catch-up looked which archives there are to read.
        var knowsArchives = false
        /// Whether every archive was read as far as it can be, but for rooms put off until their join.
        var hasEnded = false

        /// Whether the catch-up on `archive` is still to run, or runs now. A room put off until its join is not waited
        /// for.
        func isCatchingUp(on archive: ArchiveID) -> Bool {
            switch archives[archive] {
            case .waiting, .reading: true
            case .ended: false
            case nil: !knowsArchives
            }
        }
    }

    /// The connection a catch-up reads the archives over.
    private struct CatchUpSession {
        let client: XMPPClient
        let mamModule: MAMModule
        let accountID: UUID
        let accountJID: BareJID
        let progressID: UUID
    }

    /// What a catch-up gathers from the entries of the archive it reads.
    private struct CatchUpFindings {
        /// The corrections, retractions and reactions whose message was not stored yet.
        var waitingAmendments: [(amendment: MessageAmendment, conversation: Conversation)] = []
        /// Whether each room with a private chat among the entries advertises occupant ids, asked for once.
        var occupantIDSupport: [BareJID: Bool?] = [:]
        /// Whether it stored or amended anything, so the account's conversations changed.
        var hasChanges = false
        /// Whether the archive answered with a page.
        var hasPage = false
        /// The messages about calls, which are settled together once the archive was read.
        var callMessages: [ArchivedMessage] = []
        /// Whether the server keeps no archive.
        var hasNoArchive = false
    }

    /// What came of storing one archive page.
    private struct PageOutcome {
        /// Whether no entry failed to be stored. It says nothing of the entries left out once the session ended.
        var isStored = true
        /// Whether to read on after it.
        var goesOn = true
    }

    /// How many entries one catch-up query asks an archive for.
    private static let catchUpPageSize = 50
    /// How many rooms' archives one catch-up reads at once. A slow room then holds up none of the others, and the pages
    /// of many rooms don't share a slow connection until they time out together.
    private static let roomsCaughtUpAtOnce = 5

    /// Notes where the next catch-up starts, as `CatchUpStart` describes. Called on connect before the session can
    /// store anything, so messages it delivers before catch-up runs, such as ones held offline, cannot move the start
    /// past messages only the archive has. A start noted for a catch-up that has not completed is kept where it is
    /// older.
    func captureCatchUpStart(accountID: UUID) async {
        do {
            var start = CatchUpStart()
            for conversation in try await store.fetchConversations(for: accountID) {
                guard let newest = conversation.lastMessageDate else { continue }
                switch conversation.type {
                case .chat: start.chats = max(start.chats ?? newest, newest)
                case .groupchat: start.rooms[conversation.id] = newest
                }
            }
            catchUpStarts[accountID] = catchUpStarts[accountID]?.keepingOlder(start) ?? start
        } catch {
            log.warning("Could not note where catch-up starts")
            log.debug("Could not note where catch-up starts: \(error.localizedDescription)")
        }
    }

    /// Moves the start of the account's next catch-up back to a minute before each of `sends`, in its own archive or that
    /// of the send's room, so that catch-up passes over none the server has. The minute allows for the server's clock.
    func moveCatchUpStart(before sends: some Collection<OutstandingSend>, accountID: UUID) {
        guard !sends.isEmpty else { return }
        var start = CatchUpStart()
        for send in sends {
            let sendStart = send.sentAt.addingTimeInterval(-60)
            start = start.keepingOlder(send.isInRoom ? CatchUpStart(rooms: [send.conversationID: sendStart]) : CatchUpStart(chats: sendStart))
        }
        catchUpStarts[accountID] = catchUpStarts[accountID]?.keepingOlder(start) ?? start
    }

    /// Starts the account's catch-up progress anew when `event` tells that a new session began, and drops the positions
    /// and displayed markers told in the one before. A resumed stream goes on where it was. When a room that waited for its
    /// join was joined, its archive waits to be read from here on, so what the room replays next waits with it. Called in
    /// event order, ahead of the event's own task.
    func receiveCatchUpEvent(_ event: XMPPEvent, accountID: UUID) {
        if case .connected = event {
            catchUpProgress[accountID] = CatchUpProgress()
            positionsReadElsewhere[accountID] = nil
            markedElsewhere[accountID] = nil
        } else if case let .roomJoined(room, _, _) = event, let id = publishedRoomID(room, accountID: accountID),
                  deferredRoomCatchUps[accountID]?.contains(id) == true {
            catchUpProgress[accountID]?.archives[.room(id)] = .waiting
        }
    }

    private func publishedRoomID(_ room: BareJID, accountID: UUID) -> UUID? {
        openConversations.first { $0.jid == room && $0.type == .groupchat && $0.accountID == accountID }?.id
    }

    /// Waits until the catch-up on the archive that holds `conversation` ended on its account's present connection or
    /// was put off until the room's join, or until the connection ended. Returns whether there was one to wait for.
    /// Other archives, such as that of a room whose server answers slowly, are not waited for.
    public func finishCatchUp(of conversation: Conversation) async -> Bool {
        guard isCatchingUp(on: conversation) else { return false }
        for await isCatchingUp in Observations({ [weak self] in self?.isCatchingUp(on: conversation) ?? false }) where !isCatchingUp {
            break
        }
        return true
    }

    /// Whether the archive that holds `conversation` is still to be caught up on, or is right now, on its account's
    /// present connection. False for a room put off until its join, which may never come.
    public func isCatchingUp(on conversation: Conversation) -> Bool {
        guard let accountID = conversation.accountID else { return false }
        return isCatchingUp(on: Self.archive(of: conversation), accountID: accountID)
    }

    func isCatchingUp(on archive: ArchiveID, accountID: UUID) -> Bool {
        guard case .connected = accountService?.connectionStates[accountID] else { return false }
        return catchUpProgress[accountID]?.isCatchingUp(on: archive) == true
    }

    /// The messages the chat's window doesn't show yet. Told by how its archive's catch-up stands rather than only by what
    /// was noted, so none stays hidden once that ended, however it did.
    public func messagesWaitingForCatchUp(in conversationID: UUID) -> Set<UUID> {
        guard let waiting = caughtUpMessages[conversationID],
              openConversations.first(where: { $0.id == conversationID }).map(isCatchingUp(on:)) ?? true else { return [] }
        return waiting
    }

    /// Shows, chat by chat all at once, what waited in the account's chats for a catch-up that ended, or whose
    /// connection did.
    func showCaughtUpMessages(accountID: UUID) async {
        for conversation in openConversations
            where conversation.accountID == accountID && caughtUpMessages[conversation.id] != nil && !isCatchingUp(on: conversation) {
            caughtUpMessages[conversation.id] = nil
            await messagesChanged(in: conversation.id)
        }
    }

    /// Whether the account's catch-up on its present connection read every archive as far as it can be.
    func hasCatchUpEnded(accountID: UUID) -> Bool {
        catchUpProgress[accountID]?.hasEnded == true
    }

    /// Whether the archive that holds `conversation` was read to its end on the account's present connection.
    func isReadToEnd(archiveOf conversation: Conversation) -> Bool {
        guard let accountID = conversation.accountID,
              case .ended(isRead: true) = catchUpProgress[accountID]?.archives[Self.archive(of: conversation)] else { return false }
        return true
    }

    private static func archive(of conversation: Conversation) -> ArchiveID {
        switch conversation.type {
        case .chat: .account
        case .groupchat: .room(conversation.id)
        }
    }

    /// Whether a message sent at `sentTime` that an archive or a room's join history returned was missed: it is not older
    /// than `start`, and came after the account was added here. Without a start, none was. Times compare to the second.
    func isMissed(sentAt sentTime: Date, since start: Date?, accountID: UUID) -> Bool {
        guard let start, let account = accountService?.accounts.first(where: { $0.id == accountID }) else { return false }
        return sentTime.wholeSeconds >= start.wholeSeconds && sentTime.wholeSeconds > account.createdAt.wholeSeconds
    }

    /// From when on the older messages read from `conversation`'s archive were missed: from where its catch-up starts,
    /// while that is still to be read, since the older messages can then be stored first. Nil once the catch-up ended,
    /// unless its start was kept for the next one.
    func missedStartForOlderHistory(of conversation: Conversation, accountID: UUID) -> Date? {
        let archive = Self.archive(of: conversation)
        let start = switch archive {
        case .account: catchUpStarts[accountID]?.chats
        case let .room(id): catchUpStarts[accountID]?.rooms[id]
        }
        if start == nil, case .ended = catchUpProgress[accountID]?.archives[archive] { return nil }
        return start ?? firstStart(ofRoom: conversation.type == .groupchat ? conversation : nil, accountID: accountID)
    }

    /// From when on the messages in the archive of `room`, or the account's own when nil, were missed when nothing was
    /// stored to start from: since the room was stored, or since the account was added.
    private func firstStart(ofRoom room: Conversation?, accountID: UUID) -> Date? {
        guard let room else { return accountService?.accounts.first { $0.id == accountID }?.createdAt }
        return room.createdAt
    }

    /// What a read of `conversation`'s archive tells about its entries.
    func archiveRead(
        of conversation: Conversation, roomSupportsOccupantIDs: Bool?, isCatchUp: Bool, countsSince: Date?, accountID: UUID
    ) async -> ArchiveRead {
        var read = ArchiveRead(roomSupportsOccupantIDs: roomSupportsOccupantIDs, isCatchUp: isCatchUp, countsSince: countsSince)
        // A room whose features are unknown is never read, so it has no entries of the user's to tell apart.
        if conversation.type == .groupchat, let roomSupportsOccupantIDs {
            let facts = sessionFacts(for: conversation.jid, accountID: accountID)
            read.ownRoomIdentity = await ownRoomIdentity(supportsOccupantIDs: roomSupportsOccupantIDs, facts: facts)
        }
        return read
    }

    /// Catches up on what the archives hold since the start in `catchUpStarts`: the account's own archive, which holds
    /// every chat, then the rooms', a few at once. Each archive is read page by page to its end, or only its newest page
    /// when nothing is stored to start from. Its messages count as unread, and draw no attention. They show once the
    /// archive was read, without waiting for the other archives.
    ///
    /// An archive's start is let go once it was read on the session that asked. It keeps its start when it answers with
    /// a page it marks unstable, holds an entry that could not be stored, cannot be read, does not advertise
    /// `urn:xmpp:mam:2`, or has unknown features. An archive that cannot be read does not hold up the others. A room put
    /// off until its join, as `catchUp(_:from:session:)` tells, is read once it is joined, by `catchUpDeferredRoom`.
    func syncRecentHistory(accountID: UUID) async {
        let start = catchUpStarts[accountID]
        let progressID = catchUpProgressID(accountID: accountID)
        if let session = await catchUpSession(accountID: accountID) {
            do {
                let conversations = try await store.fetchConversations(for: accountID)
                // With what a command counted while the app was offline, since a catch-up that changes nothing publishes
                // nothing.
                setConversations(conversations, for: accountID)
                let rooms = conversations.filter { $0.type == .groupchat && deferredRoomCatchUps[accountID]?.contains($0.id) != true }
                noteArchives([.account] + rooms.map { .room($0.id) }, session: session)
                await catchUpOnChats(from: start?.chats, among: conversations, session: session)
                await catchUp(on: rooms, from: start?.rooms ?? [:], session: session)
            } catch {
                log.warning("Could not read which archives to catch up on")
                log.debug("Could not read which archives to catch up on: \(error)")
            }
        }
        let isAccountArchiveEnded = if case .ended = catchUpProgress[accountID]?.archives[.account] { true } else { false }
        if !isAccountArchiveEnded, catchUpProgress[accountID]?.id == progressID {
            await onCallArchiveRead?([], .incomplete, accountID)
        }
        guard catchUpProgress[accountID]?.id == progressID else { return }
        // A session that ended left out the rest, which a resumed stream doesn't read either.
        endWaiting(progressID: progressID, accountID: accountID) { archive in
            guard case let .room(id) = archive else { return true }
            return deferredRoomCatchUps[accountID]?.contains(id) != true
        }
        catchUpProgress[accountID]?.knowsArchives = true
        catchUpProgress[accountID]?.hasEnded = true
        await showCaughtUpMessages(accountID: accountID)
        onCatchUpEnded?(accountID)
    }

    /// Ends the state of those archives that still wait and that `isIncluded` picks, unless a later connection took the
    /// place of the one with `progressID`.
    private func endWaiting(progressID: UUID?, accountID: UUID, in isIncluded: (ArchiveID) -> Bool) {
        guard let progress = catchUpProgress[accountID], progress.id == progressID else { return }
        for case let (archive, .waiting) in progress.archives where isIncluded(archive) {
            catchUpProgress[accountID]?.archives[archive] = .ended(isRead: false)
        }
    }

    /// Reads the archives of `rooms`, a few at once, while the session lasts.
    private func catchUp(on rooms: [Conversation], from starts: [UUID: Date], session: CatchUpSession) async {
        await withTaskGroup(of: Void.self) { group in
            for (index, room) in rooms.enumerated() {
                if index >= Self.roomsCaughtUpAtOnce {
                    await group.next()
                }
                guard isCurrent(session) else { break }
                group.addTask { await self.catchUp(room, from: starts[room.id], session: session) }
            }
        }
    }

    /// Catches up on `room`'s archive, which was put off until the room's join, from where its catch-up starts. The
    /// room is taken off the rooms put off before it is read, so another join of it reads nothing more. When it cannot
    /// be read now, what waited in it shows, and it stays put off until its next join.
    ///
    /// A room that was not put off is left to the account's own catch-up, which can still be running then, and ends by
    /// itself.
    func catchUpDeferredRoom(_ room: BareJID, accountID: UUID) async {
        guard deferredRoomCatchUps[accountID]?.isEmpty == false else { return }
        let progressID = catchUpProgress[accountID]?.id
        guard let conversation = try? await store.fetchConversation(jid: room.description, type: .groupchat, accountID: accountID, importSourceJID: nil),
              let session = await catchUpSession(accountID: accountID)
        else {
            endWaiting(progressID: progressID, accountID: accountID) { archive in
                guard let id = publishedRoomID(room, accountID: accountID), archive == .room(id) else { return false }
                return deferredRoomCatchUps[accountID]?.contains(id) == true
            }
            await showCaughtUpMessages(accountID: accountID)
            return
        }
        guard deferredRoomCatchUps[accountID]?.remove(conversation.id) != nil else { return }
        await catchUp(conversation, from: catchUpStarts[accountID]?.rooms[conversation.id], session: session)
        if hasCatchUpEnded(accountID: accountID) {
            onCatchUpEnded?(accountID)
        }
    }

    /// Ends the catch-up on `archive`, however far it got, and lets its start go when it was read to its end, `isRead`: tries
    /// once more what waited for its message to be stored, has the calls among its entries settled, then publishes the
    /// account's conversations with what was counted, and shows what was stored.
    private func endCatchUp(on archive: ArchiveID, isRead: Bool, findings: CatchUpFindings, session: CatchUpSession) async {
        var findings = findings
        let accountID = session.accountID
        for waiting in findings.waitingAmendments.sorted(by: { $0.amendment.timestamp < $1.amendment.timestamp }) {
            // The message can have come live and still wait to be stored, while its archived copy was skipped as read already.
            if case .applied = await applyArchived(waiting.amendment, in: waiting.conversation, accountID: accountID, publishesCount: false) {
                findings.hasChanges = true
            }
        }
        if case .account = archive, catchUpProgress[accountID]?.id == session.progressID {
            let coverage: CallService.ArchiveCoverage = isRead ? .complete : findings.hasNoArchive ? .noArchive : .incomplete
            await onCallArchiveRead?(findings.callMessages, coverage, accountID)
        }
        if findings.hasChanges || !findings.callMessages.isEmpty {
            await applyPositionsReadElsewhere(accountID: accountID) { Self.archive(of: $0) == archive }
            await republishConversations(for: accountID)
        }
        // In one step with the end, or older messages read in between would count as missed.
        if isRead, isCurrent(session) {
            switch archive {
            case .account: catchUpStarts[accountID]?.chats = nil
            case let .room(id): catchUpStarts[accountID]?.rooms[id] = nil
            }
        }
        setState(.ended(isRead: isRead), of: archive, session: session)
        // After the end is known, so a chat in view takes up its messages together with where the new ones start.
        await showCaughtUpMessages(accountID: accountID)
    }

    /// Notes that `archives` are to be read on `session`, but for those it got to already.
    private func noteArchives(_ archives: [ArchiveID], session: CatchUpSession) {
        guard catchUpProgress[session.accountID]?.id == session.progressID else { return }
        catchUpProgress[session.accountID]?.archives.merge(archives.map { ($0, .waiting) }) { known, _ in known }
        catchUpProgress[session.accountID]?.knowsArchives = true
    }

    /// Notes how far the catch-up on `archive` got, unless a later connection took the session's place.
    private func setState(_ state: CatchUpProgress.ArchiveState?, of archive: ArchiveID, session: CatchUpSession) {
        guard catchUpProgress[session.accountID]?.id == session.progressID else { return }
        catchUpProgress[session.accountID]?.archives[archive] = state
    }

    private func catchUpProgressID(accountID: UUID) -> UUID {
        let progress = catchUpProgress[accountID] ?? CatchUpProgress()
        catchUpProgress[accountID] = progress
        return progress.id
    }

    /// The account's connection to read its archives over, if it is connected and archives can be read on it.
    private func catchUpSession(accountID: UUID) async -> CatchUpSession? {
        guard let client = accountService?.connectedClient(for: accountID), let mamModule = await client.module(ofType: MAMModule.self),
              let accountJID = resolvedAccountJID(for: accountID) else { return nil }
        return CatchUpSession(
            client: client, mamModule: mamModule, accountID: accountID, accountJID: accountJID, progressID: catchUpProgressID(accountID: accountID)
        )
    }

    /// Reads the account's own archive from `start` when it can be read now, storing its entries in their chats among the
    /// account's `conversations`.
    private func catchUpOnChats(from start: Date?, among conversations: [Conversation], session: CatchUpSession) async {
        var findings = CatchUpFindings()
        var isRead = false
        switch await archiveReadiness(ofRoom: nil, accountID: session.accountID) {
        case .readable:
            let countsSince = start ?? firstStart(ofRoom: nil, accountID: session.accountID)
            do {
                isRead = try await readArchive(of: nil, from: start, session: session) { page in
                    await ingestAccountArchivePage(page, countsSince: countsSince, among: conversations, findings: &findings, session: session)
                } && isCurrent(session)
            } catch {
                log.warning("Could not catch up on the account's archive")
                log.debug("Could not catch up on the account's archive: \(error.localizedDescription)")
            }
        case .notArchived:
            findings.hasNoArchive = true
        case .featuresUnknown, .ownOccupantIDUnknown:
            break
        }
        await endCatchUp(on: .account, isRead: isRead, findings: findings, session: session)
    }

    /// Reads `room`'s archive from `start` when it can be read now, unless it is being read on this session or was. A
    /// room is put off until its join when it needs the user's own occupant id, which the join tells, or when it was
    /// not joined yet and refused access, since a room can let only its occupants read.
    private func catchUp(_ room: Conversation, from start: Date?, session: CatchUpSession) async {
        let accountID = session.accountID
        let archive = ArchiveID.room(room.id)
        switch catchUpProgress[accountID]?.archives[archive] {
        case .reading, .ended: return
        case .waiting, nil: break
        }
        setState(.reading, of: archive, session: session)
        var findings = CatchUpFindings()
        let roomSupportsOccupantIDs: Bool?
        switch await archiveReadiness(ofRoom: room.jid, accountID: accountID) {
        case let .readable(supportsOccupantIDs):
            roomSupportsOccupantIDs = supportsOccupantIDs
        case .ownOccupantIDUnknown:
            if await putOffUntilJoin(room, unless: { $0.ownOccupantID(in: room.jid) != nil }, session: session) { return }
            roomSupportsOccupantIDs = true
        case .notArchived, .featuresUnknown:
            await endCatchUp(on: archive, isRead: false, findings: findings, session: session)
            return
        }
        let isJoined = { (module: MUCModule) in module.confirmedNickname(in: room.jid) != nil }
        let wasJoined = accountService?.connectedRoomModule(for: accountID).map(isJoined) == true
        var isRead = false
        do {
            do {
                isRead = try await readRoom(room, from: start, roomSupportsOccupantIDs: roomSupportsOccupantIDs, findings: &findings, session: session)
            } catch let error as XMPPStanzaError where error.errorType == .auth && !wasJoined && !findings.hasPage {
                if await putOffUntilJoin(room, unless: isJoined, session: session) { return }
                // Joined meanwhile, so it is asked once more.
                isRead = try await readRoom(room, from: start, roomSupportsOccupantIDs: roomSupportsOccupantIDs, findings: &findings, session: session)
            }
        } catch {
            log.warning("Could not catch up on a room")
            log.debug("Could not catch up on \(room.jid): \(error.localizedDescription)")
        }
        await endCatchUp(on: archive, isRead: isRead, findings: findings, session: session)
    }

    /// Reads `room`'s archive from `start`. Returns whether it was read to its end on this session.
    private func readRoom(
        _ room: Conversation, from start: Date?, roomSupportsOccupantIDs: Bool?, findings: inout CatchUpFindings, session: CatchUpSession
    ) async throws -> Bool {
        let accountID = session.accountID
        let read = await archiveRead(
            of: room, roomSupportsOccupantIDs: roomSupportsOccupantIDs, isCatchUp: true,
            countsSince: start ?? firstStart(ofRoom: room, accountID: accountID), accountID: accountID
        )
        return try await readArchive(of: room.jid, from: start, session: session) { page in
            findings.hasPage = true
            return try await ingestRoomArchivePage(page, in: room, read: read, findings: &findings, session: session)
        } && isCurrent(session)
    }

    /// Has the catch-up on `room` wait for its join, and shows what waited in the room. Returns false when `isJoined` tells
    /// that the join came before the room was waiting, so its archive can be read now.
    private func putOffUntilJoin(_ room: Conversation, unless isJoined: (MUCModule) -> Bool, session: CatchUpSession) async -> Bool {
        let accountID = session.accountID
        deferredRoomCatchUps[accountID, default: []].insert(room.id)
        if accountService?.connectedRoomModule(for: accountID).map(isJoined) == true, deferredRoomCatchUps[accountID]?.remove(room.id) != nil {
            return false
        }
        setState(nil, of: .room(room.id), session: session)
        await showCaughtUpMessages(accountID: accountID)
        return true
    }

    /// Whether an archive can be read now, and if not, why.
    enum ArchiveReadiness {
        /// The archive can be read. `roomSupportsOccupantIDs` is whether the room's features listed occupant ids when
        /// this was decided, and nil for the account's own archive. A read tells its entries' senders apart by it
        /// rather than by the features known when each entry is read, since a rejoin of the room clears those while it
        /// asks for them again.
        case readable(roomSupportsOccupantIDs: Bool?)
        /// The archive does not advertise `urn:xmpp:mam:2`, so it is not queried (XEP-0313).
        case notArchived
        /// The archive's features are not known.
        case featuresUnknown
        /// The room advertises occupant ids, and the user's own is not known, so its entries cannot be told apart from
        /// another occupant's under the user's nickname.
        case ownOccupantIDUnknown
    }

    /// Whether the archive of `room`, or the account's own when nil, can be read now, awaiting its features when they
    /// have not been asked for.
    func archiveReadiness(ofRoom room: BareJID?, accountID: UUID) async -> ArchiveReadiness {
        let info = if let room {
            await featureSource.roomInfo(room, accountID: accountID)
        } else {
            await featureSource.accountInfo(accountID: accountID)
        }
        guard let info else { return .featuresUnknown }
        guard info.supportsMessageArchive else { return .notArchived }
        guard let room else { return .readable(roomSupportsOccupantIDs: nil) }
        guard info.supportsOccupantIDs else { return .readable(roomSupportsOccupantIDs: false) }
        guard await ownOccupantID(facts: sessionFacts(for: room, accountID: accountID)) != nil else { return .ownOccupantIDUnknown }
        return .readable(roomSupportsOccupantIDs: true)
    }

    /// The page of `conversation`'s archive that `query` asks for. Throws `archiveNeedsJoin` when a room denies access
    /// and the user was not in it as it was asked, since a room can let only its occupants read. When such a room is
    /// marked destroyed, any error from it throws the same, since its address may no longer exist.
    func historyPage(
        _ query: MAMModule.Query, of conversation: Conversation, from mamModule: MAMModule, accountID: UUID
    ) async throws -> (messages: [ArchivedMessage], fin: MAMFin) {
        let roomModule = accountService?.connectedRoomModule(for: accountID)
        let isUnjoinedRoom = conversation.type == .groupchat && roomModule?.confirmedNickname(in: conversation.jid) == nil
        do {
            return try await mamModule.queryMessages(query)
        } catch let error as XMPPStanzaError where isUnjoinedRoom && (error.errorType == .auth || conversation.roomDestruction != nil) {
            throw ChatServiceError.archiveNeedsJoin(error)
        }
    }

    /// Whether `session` is still the account's, and the catch-up on it was not cancelled.
    private func isCurrent(_ session: CatchUpSession) -> Bool {
        !Task.isCancelled && accountService?.connectedClient(for: session.accountID) === session.client
    }

    /// Reads the archive of `room`, or the account's own when nil, forward from `start` until it reports its end,
    /// handing each page to `ingest` while that goes on. Without a start, only the newest page is read. Reading stops
    /// when the task is cancelled or the session that asked has ended. A page the archive marks unstable is not handed
    /// on, since its entries may still change, and ends the reading. Returns false for such a page, and when an entry
    /// could not be stored, so the archive is read again from the same start. Reading that was cut short otherwise
    /// returns true, so the caller also checks that the session is still current.
    private func readArchive(
        of room: BareJID?, from start: Date?, session: CatchUpSession, ingest: ([ArchivedMessage]) async throws -> PageOutcome
    ) async throws -> Bool {
        var after: String?
        var isStored = true
        while true {
            let query = if let start {
                MAMModule.Query(to: room, start: start.formatted(.iso8601), after: after, max: Self.catchUpPageSize)
            } else {
                MAMModule.Query(to: room, before: .lastPage, max: Self.catchUpPageSize)
            }
            let (archived, fin) = try await session.mamModule.queryMessages(query)
            guard fin.isStable else { return false }
            let page = try await ingest(archived)
            isStored = isStored && page.isStored
            guard page.goesOn, start != nil, !fin.complete, let last = fin.last, last != after, isCurrent(session) else { return isStored }
            after = last
        }
    }

    /// Takes a page's entries one after another, each to its end, so an encrypted one is stored before the next is
    /// decrypted: read again, it would only be recognized. One that cannot be stored does not hold up the ones after it.
    /// The entries left once the session ended stay for the next catch-up.
    private func ingestPage(
        _ page: [ArchivedMessage], session: CatchUpSession, _ ingest: (ArchivedMessage) async throws -> Void
    ) async -> PageOutcome {
        var outcome = PageOutcome()
        for entry in page {
            guard isCurrent(session) else {
                outcome.goesOn = false
                break
            }
            do {
                try await ingest(entry)
            } catch {
                log.warning("Could not store an archived message")
                log.debug("Could not store the archived message \(entry.messageID): \(error)")
                outcome.isStored = false
            }
        }
        return outcome
    }

    /// Files each entry of a page of the account's own archive in its chat among the account's `conversations`, and
    /// stores it there. A displayed marker that the user sent moves the chat's read position instead. The encrypted
    /// entries are decrypted in archive order, including those that only carry key material and so belong in no chat.
    private func ingestAccountArchivePage(
        _ page: [ArchivedMessage], countsSince: Date?, among conversations: [Conversation], findings: inout CatchUpFindings, session: CatchUpSession
    ) async -> PageOutcome {
        let accountID = session.accountID
        var filedIn: Set<UUID> = []
        let outcome = await ingestPage(page, session: session) { entry in
            let message = entry.forwarded.message
            guard !Self.isAboutCall(message, among: conversations) else {
                findings.callMessages.append(entry)
                return
            }
            if message.from?.bareJID == session.accountJID, message.messageType != .error, let contact = message.to?.bareJID,
               let displayedID = Self.idMarkedDisplayed(by: message) {
                await applyDisplayedMarkerSentElsewhere(naming: displayedID, inChatWith: contact, accountID: accountID, isArchived: true)
                return
            }
            var read = ArchiveRead(roomSupportsOccupantIDs: nil, isCatchUp: true, countsSince: countsSince)
            if message.carriesOMEMOPayload {
                read.decrypted[entry.messageID] = await decryptedAccountArchiveEntry(
                    entry, among: conversations, accountJID: session.accountJID, accountID: accountID
                )
            }
            let decrypted: XMPPMessage? = if case let .decrypted(message, _, _) = read.decrypted[entry.messageID] { message } else { nil }
            guard let conversation = try await catchUpConversation(for: message, decryptedAs: decrypted, among: conversations, session: session) else { return }
            if conversation.occupantNickname != nil {
                read.roomSupportsOccupantIDs = await supportsOccupantIDs(conversation.jid, findings: &findings, accountID: accountID)
            }
            filedIn.insert(conversation.id)
            try await ingest(entry, in: conversation, read: read, findings: &findings, session: session)
        }
        _ = try? await removeTranscriptsOfDeleted(filedIn)
        return outcome
    }

    /// Whether `room` advertises occupant ids, which tells who sent the entries of its private chats, asked for once for
    /// the whole read.
    private func supportsOccupantIDs(_ room: BareJID, findings: inout CatchUpFindings, accountID: UUID) async -> Bool? {
        if let known = findings.occupantIDSupport[room] { return known }
        let isSupported = await featureSource.roomInfo(room, accountID: accountID)?.supportsOccupantIDs
        findings.occupantIDSupport[room] = .some(isSupported)
        return isSupported
    }

    /// Stores a page of `room`'s archive. It goes on unless the room was deleted meanwhile, so nothing more is read into
    /// it.
    private func ingestRoomArchivePage(
        _ page: [ArchivedMessage], in room: Conversation, read: ArchiveRead, findings: inout CatchUpFindings, session: CatchUpSession
    ) async throws -> PageOutcome {
        var outcome = await ingestPage(page, session: session) { entry in
            var read = read
            read.decrypted = await decryptedEntries(of: [entry], in: room, read: read, accountID: session.accountID) { true }
            try await ingest(entry, in: room, read: read, findings: &findings, session: session)
        }
        let isDeleted = try await !removeTranscriptsOfDeleted([room.id]).isEmpty
        outcome.goesOn = outcome.goesOn && !isDeleted
        return outcome
    }

    /// Stores `entry` in `conversation`, or applies the correction, retraction or reaction it carries. One whose message
    /// is not stored yet waits for the end of the catch-up.
    private func ingest(
        _ entry: ArchivedMessage, in conversation: Conversation, read: ArchiveRead, findings: inout CatchUpFindings, session: CatchUpSession
    ) async throws {
        switch try await storeArchivedEntry(entry, in: conversation, read: read, accountJID: session.accountJID, accountID: session.accountID) {
        case .stored, .filledIn:
            findings.hasChanges = true
        case let .amendment(amendment):
            switch await applyArchived(amendment, in: conversation, accountID: session.accountID, publishesCount: false) {
            case .applied: findings.hasChanges = true
            case .ignored: break
            case .messageNotFound: findings.waitingAmendments.append((amendment, conversation))
            }
        case .nothing:
            break
        }
    }

    /// Deletes the transcripts of the conversations among `ids` that were deleted since, and returns those. An archived
    /// row stored while its conversation was being deleted recreates the transcript, which the account-purge sweep can no
    /// longer reach. Called after a page's rows are stored, so no transcript write can follow it. The chats of an account
    /// removed with its history kept belong to no account, and are not deleted.
    private func removeTranscriptsOfDeleted(_ ids: Set<UUID>) async throws -> Set<UUID> {
        let deleted = try await ids.subtracting(store.fetchAllConversations().map(\.id))
        for id in deleted {
            try? await transcripts.deleteTranscripts(for: id)
        }
        return deleted
    }

    /// The chat an entry of the account's own archive belongs in, created for a message from or to someone the account
    /// has no chat with yet. A room occupant's message goes to the private chat with them, and a correction, retraction
    /// or reaction goes only to a chat that exists. In an encrypted `message`, only `decrypted`, what it decrypted to,
    /// tells that it is one. Nil for entries that make no chat: room messages, headlines and errors; anything
    /// to or from the account's server or a room's own address; invites; private messages from a room the user has no
    /// chat with; and entries without a message, such as receipts, chat states or OMEMO key exchanges.
    private func catchUpConversation(
        for message: XMPPMessage, decryptedAs decrypted: XMPPMessage?, among conversations: [Conversation], session: CatchUpSession
    ) async throws -> Conversation? {
        let messageType = message.messageType ?? .normal
        switch messageType {
        case .groupchat, .headline, .error: return nil
        case .chat, .normal: break
        }
        let isOutgoing = message.from?.bareJID == session.accountJID
        guard let peer = isOutgoing ? message.to : message.from,
              peer.bareJID.localPart != nil || peer.bareJID.domainPart != session.accountJID.domainPart
        else { return nil }
        if MessageAmendment.isCarried(by: decrypted ?? message) {
            return await amendedConversation(chatWith: peer, messageType: messageType, accountID: session.accountID)
        }
        guard Self.holdsMessage(message) else { return nil }
        guard Self.isRoom(peer.bareJID, among: conversations) else {
            // The live path shows an invite, or a room's private message, as an event of its own, never in a chat.
            guard message.isEncrypted || !message.hasClassifiedEvent else { return nil }
            return try await findOrCreateConversation(for: peer.bareJID, accountID: session.accountID)
        }
        guard case let .full(occupant) = peer, message.isEncrypted || !message.carriesInvite else { return nil }
        return try await findOrCreateMUCPMConversation(for: occupant.bareJID, nickname: occupant.resourcePart, accountID: session.accountID)
    }

    /// The id of the message that `message` marks as displayed, when it holds nothing to show itself. A marker in an
    /// encrypted message counts for nothing, even beside one that only carries keys, since the encryption does not cover
    /// it.
    static func idMarkedDisplayed(by message: XMPPMessage) -> String? {
        guard !message.isEncrypted, !holdsMessage(message) else { return nil }
        return message.element.child(named: ChatMarkerType.displayed.rawValue, namespace: XMPPNamespaces.chatMarkers)?.attribute("id")
    }

    /// Whether `message` holds something to show: a body or attachment, an OMEMO payload, or a message
    /// encrypted with another method. An OMEMO message without a payload only manages keys.
    private static func holdsMessage(_ message: XMPPMessage) -> Bool {
        if message.carriesOMEMOPayload {
            return !message.carriesOnlyOMEMOKeys
        }
        return message.body != nil || !InboundMessageMetadata(message).attachments.isEmpty || message.isEncrypted
    }
}
