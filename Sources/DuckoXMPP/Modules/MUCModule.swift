import Logging
import struct os.OSAllocatedUnfairLock

private let log = Logger(label: "im.ducko.xmpp.muc")

/// The rooms a `MUCModule` tracks and the invitations it sent, for the module that takes over when the stream is resumed.
public struct MUCResumeState: Sendable {
    fileprivate let rooms: [BareJID: MUCModule.RoomState]
    fileprivate let pendingNickChanges: [BareJID: [String: RoomOccupant]]
    fileprivate let roomInfo: [BareJID: ServiceDiscoveryModule.InfoResult]
    fileprivate let sentInvites: [String: MUCModule.SentInvite]
}

/// Implements XEP-0045 Multi-User Chat — room join/leave, occupant tracking, group messaging, and invitations.
public final class MUCModule: XMPPModule, Sendable {
    /// Errors from the MUC module.
    public enum MUCError: Error {
        case invalidNickname(String)
        /// A rejoin found the room left, or joined anew, while it waited.
        case roomLeft(BareJID)
    }

    /// Normalizes a user-supplied nickname via PRECIS OpaqueString, throwing on failure so every
    /// nickname-bearing entry point rejects an invalid nick consistently.
    private static func normalizedNickname(_ nickname: String) throws -> String {
        guard let normalized = FullJID.normalizeResourcePart(nickname) else {
            throw MUCError.invalidNickname(nickname)
        }
        return normalized
    }

    // MARK: - State

    /// Self-ping interval for detecting silent MUC disconnections (XEP-0410).
    private let selfPingInterval: Duration

    struct RoomState {
        /// Tells this join apart from a later one of the same room, whatever nickname either asked for, including one
        /// carried over a resume.
        let joinID = UInt64.random(in: .min ... .max)
        var nickname: String
        /// Whether the room confirmed `nickname` with the user's own presence. Until then the join is pending, and
        /// another occupant may still hold the nickname asked for.
        var isJoined = false
        var password: String?
        var occupants: [String: RoomOccupant] = [:]
        var subject: String?
        var flags: Set<RoomFlag> = []
        /// The occupant id the room gave the user's own presence.
        var ownOccupantID: String?
        /// A token for each occupant's continuous presence under its nickname, by nickname.
        var presenceSessions: [String: String] = [:]
        var lastActivity: ContinuousClock.Instant = .now

        var confirmedNickname: String? {
            isJoined ? nickname : nil
        }

        var occupancy: RoomOccupancy {
            RoomOccupancy(nickname: nickname, occupants: Array(occupants.values), subject: subject, flags: flags, ownOccupantID: ownOccupantID)
        }
    }

    /// An invitation the client took. Its bounce is known by the stanza's id and by its sender, the invitee. It tells
    /// the room only when the server repeats the invitation, so the room is noted here.
    struct SentInvite {
        let room: BareJID
        let invitee: BareJID
    }

    struct State {
        var context: ModuleContext?
        var rooms: [BareJID: RoomState] = [:]
        var pendingNickChanges: [BareJID: [String: RoomOccupant]] = [:]
        /// Each room's disco#info, kept apart from `rooms` so a rejoin's fresh `RoomState` keeps it.
        var knownRoomInfo: [BareJID: ServiceDiscoveryModule.InfoResult] = [:]
        var selfPingTasks: [BareJID: Task<Void, Never>] = [:]
        var roomRequestWaits: [RoomRequestKey: RoomRequestWait] = [:]
        /// The invitations sent in this session that did not bounce, by the id of their stanza. Nothing confirms one
        /// (XEP-0249), so each stays until the session ends.
        var sentInvites: [String: SentInvite] = [:]

        /// Stops tracking `room`, returning its self-ping task for the caller to cancel outside the lock.
        mutating func removeRoom(_ room: BareJID) -> Task<Void, Never>? {
            rooms.removeValue(forKey: room)
            pendingNickChanges.removeValue(forKey: room)
            return selfPingTasks.removeValue(forKey: room)
        }
    }

    let state: OSAllocatedUnfairLock<State>
    private let presenceModule: PresenceModule?

    public var features: [String] {
        [XMPPNamespaces.muc, XMPPNamespaces.mucDirectInvite, XMPPNamespaces.messageCorrect]
    }

    public init(selfPingInterval: Duration = .seconds(900), resuming: MUCResumeState? = nil, presenceModule: PresenceModule? = nil) {
        self.selfPingInterval = selfPingInterval
        self.presenceModule = presenceModule
        var initial = State()
        if let resuming {
            initial.rooms = resuming.rooms
            initial.pendingNickChanges = resuming.pendingNickChanges
            initial.knownRoomInfo = resuming.roomInfo
            initial.sentInvites = resuming.sentInvites
        }
        self.state = OSAllocatedUnfairLock(initialState: initial)
    }

    public func setUp(_ context: ModuleContext) {
        state.withLock { $0.context = context }
    }

    // MARK: - Lifecycle

    public func handleSessionEstablished(resumed: Bool) {
        // A fresh session is in no room and gets no bounce of the old one, so what was carried for a resume no longer
        // applies.
        guard !resumed else { return }
        state.withLock { state in
            state.rooms.removeAll()
            state.pendingNickChanges.removeAll()
            state.knownRoomInfo.removeAll()
            state.sentInvites.removeAll()
        }
    }

    public func handleResume() async throws {
        for room in state.withLock({ Array($0.rooms.keys) }) {
            startSelfPing(for: room)
        }
    }

    /// Keeps the rooms and their occupants, so `resumeState` still describes them after the teardown.
    public func handleDisconnect() async {
        let tasks = state.withLock { state -> [Task<Void, Never>] in
            defer { state.selfPingTasks.removeAll() }
            return Array(state.selfPingTasks.values)
        }
        for task in tasks {
            task.cancel()
        }
        endRequestWaits { _ in true }
    }

    // MARK: - Presence Handling

    /// Groups parsed presence info passed between presence-handling methods.
    private struct PresenceInfo {
        let roomJID: BareJID
        let nickname: String
        let occupant: RoomOccupant
        let item: XMLElement?
        let mucUser: XMLElement?
        let statusCodes: Set<Int>
        let occupantID: String?
        var isSelfPresence: Bool {
            statusCodes.contains(110)
        }

        /// Whether the presence is the user's: the room says so with status 110, or it names the nickname the room
        /// already confirmed as the user's. XEP-0045's ban, affiliation and destroy examples leave out the 110. While a
        /// join is pending, the nickname asked for may be another occupant's.
        func isOwn(in state: State) -> Bool {
            isSelfPresence || state.rooms[roomJID]?.confirmedNickname == nickname
        }
    }

    public func handlePresence(_ presence: XMPPPresence) throws {
        guard let from = presence.from,
              case let .full(fullJID) = from else { return }

        let roomJID = fullJID.bareJID
        let nickname = fullJID.resourcePart

        let (isTracked, context) = state.withLock { ($0.rooms[roomJID] != nil, $0.context) }
        guard isTracked else { return }

        if presence.presenceType == .error {
            handleErrorPresence(presence, roomJID: roomJID, context: context)
            return
        }

        let mucUser = presence.element.child(named: "x", namespace: XMPPNamespaces.mucUser)
        let item = mucUser?.child(named: "item")
        let occupant: RoomOccupant = if let item, let parsed = RoomOccupant.parse(item, nickname: nickname) {
            parsed
        } else {
            RoomOccupant(nickname: nickname, affiliation: .none, role: .participant)
        }

        let info = PresenceInfo(
            roomJID: roomJID, nickname: nickname, occupant: occupant,
            item: item, mucUser: mucUser, statusCodes: parseStatusCodes(mucUser), occupantID: presence.occupantID
        )

        if presence.presenceType == .unavailable {
            handleUnavailablePresence(info, context: context)
        } else {
            handleAvailablePresence(info, context: context)
        }
    }

    /// A refused nickname change that `changeNickname` waits for, matched by the id the room echoes, goes to that wait.
    /// A refused join (wrong password, banned, members-only, nickname in use) stops tracking its room and is reported
    /// with the nickname it asked for. Any other error for a room already joined leaves the room as it was.
    private func handleErrorPresence(_ presence: XMPPPresence, roomJID: BareJID, context: ModuleContext?) {
        let error = XMPPStanzaError.parse(from: presence.element.child(named: "error"))
            ?? XMPPStanzaError(errorType: .cancel, condition: .undefinedCondition)
        if let id = presence.id, endRequestWait(RoomRequestKey(room: roomJID, id: id, kind: .nicknameChange), refusal: error) {
            log.info("Nickname change refused with \(error.condition.rawValue)")
            log.debug("The room that refused the nickname change is \(roomJID)")
            return
        }
        let (refusedNickname, pingTask) = state.withLock { state -> (String?, Task<Void, Never>?) in
            guard let room = state.rooms[roomJID], !room.isJoined else { return (nil, nil) }
            return (room.nickname, state.removeRoom(roomJID))
        }
        guard let refusedNickname else { return }
        pingTask?.cancel()
        log.info("Room join refused with \(error.condition.rawValue)")
        log.debug("The room that refused the join is \(roomJID)")
        context?.emitEvent(.roomJoinRefused(room: roomJID, nickname: refusedNickname, error: error))
    }

    private func handleUnavailablePresence(_ info: PresenceInfo, context: ModuleContext?) {
        // Nick change (status 303): store old occupant under new nick, don't emit leave
        if info.statusCodes.contains(303), let newNick = info.item?.attribute("nick") {
            let isOwn = state.withLock { state in
                var pending = state.pendingNickChanges[info.roomJID] ?? [:]
                pending[newNick] = info.occupant
                state.pendingNickChanges[info.roomJID] = pending
                state.rooms[info.roomJID]?.presenceSessions.removeValue(forKey: info.nickname)
                return info.isOwn(in: state)
            }
            // The user's own 303 confirms the change, under the nickname asked for or one the room gave instead (210).
            if isOwn {
                endNickChangeWaits(in: info.roomJID)
            }
            return
        }

        // The room's destruction reaches each occupant as its own unavailable presence carrying <destroy/>, without
        // status 110 in XEP-0045 §10.9's example.
        if let destroy = info.mucUser?.child(named: "destroy") {
            let (isOwn, pingTask) = state.withLock { state -> (Bool, Task<Void, Never>?) in
                guard info.isOwn(in: state) else { return (false, nil) }
                return (true, state.removeRoom(info.roomJID))
            }
            if isOwn {
                pingTask?.cancel()
                let reason = destroy.child(named: "reason")?.textContent
                let alternateVenue = destroy.attribute("jid").flatMap { BareJID.parse($0) }
                log.info("A joined room was destroyed")
                log.debug("The destroyed room is \(info.roomJID)")
                context?.emitEvent(.roomDestroyed(room: info.roomJID, reason: reason, alternateVenue: alternateVenue))
                return
            }
        }

        // Parse leave reason from MUC status codes
        let itemReason = info.item?.child(named: "reason")?.textContent
        let itemActor = info.item?.child(named: "actor")?.attribute("nick")
        let leaveReason: OccupantLeaveReason? = if info.statusCodes.contains(301) {
            .banned(actor: itemActor, reason: itemReason)
        } else if info.statusCodes.contains(307) {
            .kicked(actor: itemActor, reason: itemReason)
        } else if info.statusCodes.contains(321) {
            .affiliationChanged(actor: itemActor, reason: itemReason)
        } else if info.statusCodes.contains(332) {
            .serviceShutdown
        } else {
            nil
        }

        handleOccupantLeft(info, leaveReason: leaveReason, context: context)
    }

    private func handleAvailablePresence(_ info: PresenceInfo, context: ModuleContext?) {
        // Check if this is the second half of a nick change
        let pendingOccupant = state.withLock { state -> RoomOccupant? in
            state.pendingNickChanges[info.roomJID]?.removeValue(forKey: info.nickname)
        }

        if let pendingOccupant {
            let oldNickname = pendingOccupant.nickname
            let session = context?.generateID()
            state.withLock { state in
                state.rooms[info.roomJID]?.occupants.removeValue(forKey: oldNickname)
                state.rooms[info.roomJID]?.occupants[info.nickname] = info.occupant
                // A new nickname is a new full JID, so the presence under the old one does not continue.
                state.rooms[info.roomJID]?.presenceSessions[info.nickname] = session
                if info.isSelfPresence {
                    // The user's own presence confirms the new nickname, as it confirms a join.
                    state.rooms[info.roomJID]?.nickname = info.nickname
                    state.rooms[info.roomJID]?.isJoined = true
                }
            }
            log.debug("Occupant \(oldNickname) changed nick to \(info.nickname) in \(info.roomJID)")
            context?.emitEvent(.roomOccupantNickChanged(
                room: info.roomJID, oldNickname: oldNickname, occupant: info.occupant, isSelf: info.isSelfPresence
            ))
        } else if info.isSelfPresence {
            handleSelfJoined(info, context: context)
        } else {
            handleOccupantJoined(roomJID: info.roomJID, nickname: info.nickname, occupant: info.occupant, context: context)
        }
    }

    private func handleSelfJoined(_ info: PresenceInfo, context: ModuleContext?) {
        let (roomJID, nickname, occupant, statusCodes) = (info.roomJID, info.nickname, info.occupant, info.statusCodes)
        let session = context?.generateID()
        let flags: Set<RoomFlag> = {
            var result = Set<RoomFlag>()
            if statusCodes.contains(100) { result.insert(.nonAnonymous) }
            if statusCodes.contains(170) { result.insert(.logged) }
            return result
        }()

        let (occupancy, previous) = state.withLock { state -> (RoomOccupancy, RoomOccupant?) in
            // The room relays every presence the user sends, so a self-presence under the nickname the user is already
            // in the room with is an update of that occupant, not another join.
            let previous = state.rooms[roomJID].flatMap { $0.isJoined && $0.nickname == nickname ? $0.occupants[nickname] : nil }
            // XEP-0045 status code 210: the room may give the user another nickname than the one asked for.
            state.rooms[roomJID]?.nickname = nickname
            state.rooms[roomJID]?.isJoined = true
            state.rooms[roomJID]?.occupants[nickname] = occupant
            state.rooms[roomJID]?.flags = flags
            // Kept even before the room's features are known, as for a room this join created.
            state.rooms[roomJID]?.ownOccupantID = info.occupantID
            state.rooms[roomJID]?.startPresenceSession(of: nickname, id: session)
            state.rooms[roomJID]?.lastActivity = .now
            guard let room = state.rooms[roomJID] else {
                return (RoomOccupancy(nickname: nickname, occupants: [occupant], subject: nil, flags: flags, ownOccupantID: info.occupantID), previous)
            }
            return (room.occupancy, previous)
        }
        if let previous {
            if previous != occupant {
                context?.emitEvent(.roomOccupantUpdated(room: roomJID, occupant: occupant))
            }
            return
        }
        let isNewlyCreated = statusCodes.contains(201)
        if isNewlyCreated, knownRoomInfo(for: roomJID) == nil {
            // A room this join created had nothing to answer before it existed.
            Task { _ = await roomInfo(for: roomJID, timeout: Self.joinRoomInfoTimeout) }
        }
        log.info("Joined a room\(isNewlyCreated ? " [new room]" : "")")
        log.debug("The joined room is \(roomJID), as \(nickname)")
        context?.emitEvent(.roomJoined(room: roomJID, occupancy: occupancy, isNewlyCreated: isNewlyCreated))
        startSelfPing(for: roomJID)
    }

    /// A room relays every presence an occupant sends, so an available presence from someone already present is an
    /// update, not a join.
    private func handleOccupantJoined(roomJID: BareJID, nickname: String, occupant: RoomOccupant, context: ModuleContext?) {
        let session = context?.generateID()
        let previous = state.withLock { state -> RoomOccupant? in
            let previous = state.rooms[roomJID]?.occupants[nickname]
            state.rooms[roomJID]?.occupants[nickname] = occupant
            state.rooms[roomJID]?.startPresenceSession(of: nickname, id: session)
            state.rooms[roomJID]?.lastActivity = .now
            return previous
        }
        if previous == nil {
            log.debug("Occupant \(nickname) joined \(roomJID)")
            context?.emitEvent(.roomOccupantJoined(room: roomJID, occupant: occupant))
        } else if previous != occupant {
            context?.emitEvent(.roomOccupantUpdated(room: roomJID, occupant: occupant))
        }
    }

    /// A departure that is not the user's own (`PresenceInfo.isOwn`), such as another occupant's under the nickname a
    /// pending join asked for, leaves the room tracked.
    private func handleOccupantLeft(_ info: PresenceInfo, leaveReason: OccupantLeaveReason?, context: ModuleContext?) {
        let roomJID = info.roomJID
        let nickname = info.nickname
        let (isSelf, pingTask) = state.withLock { state -> (Bool, Task<Void, Never>?) in
            state.rooms[roomJID]?.occupants.removeValue(forKey: nickname)
            state.rooms[roomJID]?.presenceSessions.removeValue(forKey: nickname)
            let selfLeft = info.isOwn(in: state)
            return (selfLeft, selfLeft ? state.removeRoom(roomJID) : nil)
        }
        pingTask?.cancel()

        if isSelf {
            log.info("Left a room")
            log.debug("The room left is \(roomJID)")
        } else {
            log.debug("Occupant \(nickname) left \(roomJID)")
        }

        context?.emitEvent(.roomOccupantLeft(room: roomJID, occupant: info.occupant, reason: leaveReason, isSelf: isSelf))
    }

    // MARK: - Message Handling

    public func handleMessage(_ message: XMPPMessage) throws {
        // `ChatModule` reports every message error and asks `handleErrorMessage` first. An error can repeat what was
        // sent, so its other children are never read.
        guard message.messageType != .error else { return }

        // Children next to an encrypted payload are outside the encryption (XEP-0420), so an encrypted message is never
        // taken as an invite.
        if !message.isEncrypted, handleInvite(message) { return }

        // MUC Private Message (XEP-0045 §7.5): type="chat" from a tracked room occupant
        if handlePrivateMessage(message) { return }

        // Only handle groupchat messages for tracked rooms
        guard message.messageType == .groupchat,
              let from = message.from else { return }

        let roomJID = from.bareJID
        let isTracked = state.withLock { $0.rooms[roomJID] != nil }
        guard isTracked else { return }

        // Children next to an encrypted payload are outside the encryption, so an encrypted message is never a subject
        // change or an amendment. An OMEMO message is classified by OMEMOModule after decryption, and any other one,
        // with or without a body, shows only a notice (XEP-0380).
        if message.isEncrypted {
            if !message.carriesOMEMOPayload { emitRoomMessage(message, in: roomJID) }
            return
        }

        if handleSubjectChange(message, from: from, roomJID: roomJID) { return }

        if handleAmendment(message, from: from, roomJID: roomJID) { return }

        guard message.body != nil else { return }
        emitRoomMessage(message, in: roomJID)
    }

    /// Handles a subject change. Returns whether `message` was one: only a subject with neither a body nor a thread is
    /// (XEP-0045 §8.1). An empty subject clears it.
    private func handleSubjectChange(_ message: XMPPMessage, from: JID, roomJID: BareJID) -> Bool {
        guard let subjectElement = message.element.child(named: "subject"), message.element.child(named: "body") == nil,
              message.element.child(named: "thread") == nil else { return false }
        let subject = subjectElement.textContent
        let (context, ownNickname) = state.withLock { state in
            state.rooms[roomJID]?.subject = subject
            return (state.context, state.rooms[roomJID]?.confirmedNickname)
        }
        context?.emitEvent(.roomSubjectChanged(room: roomJID, subject: subject, setter: from))
        // Not every room echoes the id, so the text tells the confirmation from an older topic of the user's own, which a
        // join replays. XEP-0045 §8.1 lets the room send it from the setter's address or its own.
        let isOwnOrRoom = switch from {
        case .bare: true
        case let .full(setter): setter.resourcePart == ownNickname
        }
        if isOwnOrRoom {
            endTopicWaits(in: roomJID, for: subject ?? "")
        }
        return true
    }

    /// Takes a message error that answers something this module sent: a refused subject that `setSubject` waits for,
    /// matched by its id and room, or a bounced invitation. Returns whether `message` was one.
    func handleErrorMessage(_ message: XMPPMessage, error: XMPPStanzaError) -> Bool {
        guard let id = message.id, let sender = message.from?.bareJID else { return false }
        if endTopicWait(in: sender, id: id, refusal: error) {
            log.info("Subject change refused with \(error.condition.rawValue)")
            log.debug("The room that refused the subject change is \(sender)")
            return true
        }
        return handleInviteBounce(id: id, from: sender, error: error)
    }

    /// Reports the bounce of an invitation `inviteUser` sent, matched by its id and invitee. Returns whether the error
    /// was one.
    private func handleInviteBounce(id: String, from sender: BareJID, error: XMPPStanzaError) -> Bool {
        let (invite, context) = state.withLock { state -> (SentInvite?, ModuleContext?) in
            guard state.sentInvites[id]?.invitee == sender else { return (nil, nil) }
            return (state.sentInvites.removeValue(forKey: id), state.context)
        }
        guard let invite else { return false }
        log.info("Room invite bounced with \(error.condition.rawValue)")
        log.debug("The bounced invite is to \(invite.room) for \(invite.invitee)")
        context?.emitEvent(.roomInviteBounced(room: invite.room, invitee: invite.invitee, error: error))
        return true
    }

    private func emitRoomMessage(_ message: XMPPMessage, in roomJID: BareJID) {
        recordActivity(in: roomJID)?.emitEvent(.roomMessageReceived(message, author: roomAuthor(of: message, in: roomJID)))
    }

    /// Notes that the room just sent something, which puts off the next self-ping, and returns the context to report it
    /// with.
    func recordActivity(in roomJID: BareJID) -> ModuleContext? {
        state.withLock { state in
            state.rooms[roomJID]?.lastActivity = .now
            return state.context
        }
    }

    /// Handles a mediated (XEP-0045 §7.8.2) or direct (XEP-0249) invite. Returns whether `message` was one.
    private func handleInvite(_ message: XMPPMessage) -> Bool {
        if let mucUser = message.element.child(named: "x", namespace: XMPPNamespaces.mucUser),
           let invite = mucUser.child(named: "invite") {
            handleMediatedInvite(message: message, invite: invite, mucUser: mucUser)
            return true
        }
        if let conference = message.element.child(named: "x", namespace: XMPPNamespaces.mucDirectInvite) {
            handleDirectInvite(message: message, conference: conference)
            return true
        }
        return false
    }

    private func handleMediatedInvite(message: XMPPMessage, invite: XMLElement, mucUser: XMLElement) {
        guard let roomJID = message.from?.bareJID,
              let fromString = invite.attribute("from"),
              let from = JID.parse(fromString) else { return }

        let reason = invite.child(named: "reason")?.textContent
        let password = mucUser.child(named: "password")?.textContent
        let roomInvite = RoomInvite(room: roomJID, from: from, reason: reason, password: password)

        let context = state.withLock { $0.context }
        log.info("Received a mediated room invite")
        log.debug("The mediated invite is to \(roomJID) from \(from)")
        context?.emitEvent(.roomInviteReceived(roomInvite))
    }

    private func handleDirectInvite(message: XMPPMessage, conference: XMLElement) {
        guard let jidString = conference.attribute("jid"),
              let roomJID = BareJID.parse(jidString),
              let from = message.from else { return }

        let reason = conference.attribute("reason")
        let password = conference.attribute("password")
        let isContinuation = conference.attribute("continue") == "true"
        let thread = conference.attribute("thread")
        let roomInvite = RoomInvite(room: roomJID, from: from, reason: reason, password: password, isDirect: true, isContinuation: isContinuation, thread: thread)

        let context = state.withLock { $0.context }
        log.info("Received a direct room invite")
        log.debug("The direct invite is to \(roomJID) from \(from)")
        context?.emitEvent(.roomInviteReceived(roomInvite))
    }

    /// Returns `true` if the message was a MUC PM from a tracked room. A correction, retraction or reaction is left
    /// to `ChatModule`, which classifies it for 1:1 and private chats alike, so its fallback body is never shown. An
    /// OMEMO message is left to `OMEMOModule`, as a body or file link next to its payload is outside the encryption.
    private func handlePrivateMessage(_ message: XMPPMessage) -> Bool {
        guard message.messageType == .chat,
              let from = message.from,
              case let .full(fullJID) = from else { return false }
        let roomJID = fullJID.bareJID
        let context: ModuleContext? = state.withLock { state in
            guard state.rooms[roomJID] != nil else { return nil }
            return state.context
        }
        guard let context else { return false }
        if !message.carriesAmendment, !message.carriesOMEMOPayload {
            context.emitEvent(.mucPrivateMessageReceived(message, author: roomAuthor(of: message, in: roomJID)))
        }
        return true
    }

    // MARK: - Public API

    /// Joins a MUC room with the given nickname. A room the user is in already keeps its occupants, subject and
    /// self-ping. There the same nickname asks the room for nothing, and another one is a nickname change, since
    /// XEP-0045 reads a join presence to a room the user is in as one.
    @discardableResult
    public func joinRoom(
        _ room: BareJID, nickname: String, password: String? = nil, history: RoomHistoryFetch = .initial
    ) async throws -> RoomJoinOutcome {
        // Normalize once at the room-state boundary so the stored nickname matches the
        // OpaqueString-normalized form that incoming presence (parsed via FullJID) carries.
        let nickname = try Self.normalizedNickname(nickname)
        let confirmedNickname = state.withLock { state -> String? in
            guard let confirmed = state.rooms[room]?.confirmedNickname else { return nil }
            if let password {
                state.rooms[room]?.password = password
            }
            return confirmed
        }
        if let confirmedNickname {
            guard confirmedNickname != nickname else { return .alreadyJoined }
            try await changeNickname(in: room, to: nickname)
            return .changingNickname
        }
        try await rejoinRoom(room, nickname: nickname, password: password, history: history)
        return .joining
    }

    /// Joins `room` afresh, dropping what the module tracked for it, as after the room let the user go without the
    /// client noticing. With `whileTracked`, the join goes out only if the join the module tracked for the room before
    /// the feature wait is still the tracked one afterwards. Otherwise it throws `roomLeft`, so a leave or a new join
    /// under any nickname in that time stands.
    public func rejoinRoom(
        _ room: BareJID, nickname: String, password: String? = nil, history: RoomHistoryFetch = .initial, whileTracked: Bool = false
    ) async throws {
        guard let context = state.withLock({ $0.context }) else { return }
        let nickname = try Self.normalizedNickname(nickname)
        let password = password ?? state.withLock { $0.rooms[room]?.password }
        // Every join asks afresh, since the room may have changed its features since it last answered. The answer is
        // stored before the join goes out, so it is in place for the room's first stanzas. One that does not come
        // leaves the features unknown.
        let trackedJoin = state.withLock { state in
            _ = state.knownRoomInfo.removeValue(forKey: room)
            return state.rooms[room]?.joinID
        }
        _ = await roomInfo(for: room, timeout: Self.joinRoomInfoTimeout)
        if whileTracked, trackedJoin == nil || state.withLock({ $0.rooms[room]?.joinID }) != trackedJoin {
            throw MUCError.roomLeft(room)
        }

        let presence = buildJoinPresence(room: room, nickname: nickname, password: password, history: history, context: context)
        // The room is tracked from the moment the client takes the join: stream management re-sends it on a resume
        // even when the write fails, so it has to be carried. A join the client refuses leaves the room as it was.
        try await context.sendStanza(presence) { [state] in
            let existingPingTask = state.withLock { state -> Task<Void, Never>? in
                state.rooms[room] = RoomState(nickname: nickname, password: password)
                return state.selfPingTasks.removeValue(forKey: room)
            }
            existingPingTask?.cancel()
        }
        log.info("Joining a room")
        log.debug("The room being joined is \(room), as \(nickname)")
    }

    /// Leaves a MUC room.
    public func leaveRoom(_ room: BareJID) async throws {
        guard let context = state.withLock({ $0.context }), let nickname = state.withLock({ $0.rooms[room]?.nickname }),
              let fullJID = FullJID(bareJID: room, resourcePart: nickname) else { return }

        let presence = XMPPPresence(type: .unavailable, to: .full(fullJID))
        // A leave the client refuses keeps the room tracked: a resumed stream is still in it.
        try await context.sendStanza(presence) { [state] in
            let pingTask = state.withLock { $0.removeRoom(room) }
            pingTask?.cancel()
        }
        log.info("Leaving a room")
        log.debug("The room being left is \(room)")
    }

    /// Sends a groupchat message to a room. An encrypted message carries no body.
    public func sendMessage(
        to room: BareJID, body: String?, id: String? = nil,
        markable: Bool = false, additionalElements: [XMLElement] = []
    ) async throws {
        guard let context = state.withLock({ $0.context }) else { return }
        let stanzaID = id ?? context.generateID()
        var message = XMPPMessage(type: .groupchat, to: .bare(room), originID: stanzaID)
        message.body = body
        if markable {
            let markableElement = XMLElement(name: "markable", namespace: XMPPNamespaces.chatMarkers)
            message.element.addChild(markableElement)
        }
        for element in additionalElements {
            message.element.addChild(element)
        }
        try await context.sendStanza(message)
    }

    /// Sends a private message to a room occupant (XEP-0045 §7.5). One that only carries reactions has no body.
    public func sendPrivateMessage(
        to room: BareJID, nickname: String, body: String?, id: String? = nil, additionalElements: [XMLElement] = []
    ) async throws {
        guard let context = state.withLock({ $0.context }) else { return }
        let nickname = try Self.normalizedNickname(nickname)
        guard let fullJID = FullJID(bareJID: room, resourcePart: nickname) else { return }
        let stanzaID = id ?? context.generateID()
        var message = XMPPMessage(type: .chat, to: .full(fullJID), originID: stanzaID)
        message.body = body
        let mucUser = XMLElement(name: "x", namespace: XMPPNamespaces.mucUser)
        message.element.addChild(mucUser)
        for element in additionalElements {
            message.element.addChild(element)
        }
        try await context.sendStanza(message)
    }

    /// Sends a moderation request (XEP-0425) to retract a message by stanza-id.
    public func moderateMessage(room: BareJID, stanzaID: String, reason: String? = nil) async throws {
        guard let context = state.withLock({ $0.context }) else { return }
        var iq = XMPPIQ(type: .set, to: .bare(room), id: context.generateID())
        var moderate = XMLElement(
            name: "moderate",
            namespace: XMPPNamespaces.messageModerate,
            attributes: ["id": stanzaID]
        )
        let retract = XMLElement(name: "retract", namespace: XMPPNamespaces.messageRetract)
        moderate.addChild(retract)
        if let reason {
            var reasonElement = XMLElement(name: "reason")
            reasonElement.addText(reason)
            moderate.addChild(reasonElement)
        }
        iq.element.addChild(moderate)
        _ = try await context.sendIQ(iq)
    }

    /// Changes the room's subject, which an empty one clears. It waits up to `refusalWait` for the room's answer and
    /// throws the room's refusal, if any. It returns as soon as the room confirms the change. It also returns once the
    /// wait runs out or the connection drops, which leaves the outcome unknown.
    public func setSubject(in room: BareJID, subject: String, refusalWait: Duration = .seconds(5)) async throws {
        guard let context = state.withLock({ $0.context }) else { return }
        let id = context.generateID()
        var message = XMPPMessage(type: .groupchat, to: .bare(room), id: id)
        message.subject = subject
        let key = RoomRequestKey(room: room, id: id, kind: .topic(subject))
        try await sendRequest(message, as: key, refusalWait: refusalWait, context: context)
    }

    /// Sends a direct invitation (XEP-0249) to a user. One that comes back is reported as `roomInviteBounced`.
    public func inviteUser(
        _ jid: BareJID,
        to room: BareJID,
        reason: String? = nil,
        password: String? = nil,
        isContinuation: Bool = false,
        thread: String? = nil
    ) async throws {
        guard let context = state.withLock({ $0.context }) else { return }
        let id = context.generateID()
        var message = XMPPMessage(type: .normal, to: .bare(jid), id: id)
        var conference = XMLElement(name: "x", namespace: XMPPNamespaces.mucDirectInvite, attributes: ["jid": room.description])
        if let reason { conference.setAttribute("reason", value: reason) }
        if let password { conference.setAttribute("password", value: password) }
        if isContinuation { conference.setAttribute("continue", value: "true") }
        if let thread { conference.setAttribute("thread", value: thread) }
        message.element.addChild(conference)
        // Noted once the client takes the invitation, before any bounce can be dispatched.
        try await context.sendStanza(message) { [state] in
            state.withLock { $0.sentInvites[id] = SentInvite(room: room, invitee: jid) }
        }
    }

    /// Declines a MUC room invitation (XEP-0045 §7.8).
    public func declineInvite(room: BareJID, inviter: JID, reason: String? = nil) async throws {
        guard let context = state.withLock({ $0.context }) else { return }
        var decline = XMLElement(name: "decline", attributes: ["to": inviter.description])
        appendReason(reason, to: &decline)
        var mucUser = XMLElement(name: "x", namespace: XMPPNamespaces.mucUser)
        mucUser.addChild(decline)
        var message = XMPPMessage(type: .normal, to: .bare(room))
        message.element.addChild(mucUser)
        try await context.sendStanza(message)
    }

    /// Kicks an occupant from the room by nickname.
    public func kickOccupant(nickname: String, from room: BareJID, reason: String? = nil) async throws {
        try await setRole(nickname: nickname, in: room, to: .none, reason: reason)
    }

    /// Bans a user from the room by JID.
    public func banUser(jid: BareJID, from room: BareJID, reason: String? = nil) async throws {
        try await setAffiliation(jid: jid, in: room, to: .outcast, reason: reason)
    }

    /// Discovers rooms on a MUC service using disco#items.
    public func discoverRooms(on service: String) async throws -> [(jid: BareJID, name: String?)] {
        guard let context = state.withLock({ $0.context }), let serviceJID = BareJID.parse(service) else { return [] }
        return try await ServiceDiscoveryModule.queryItems(for: .bare(serviceJID), context: context).compactMap { item in
            guard case let .bare(jid) = item.jid else { return nil }
            return (jid: jid, name: item.name)
        }
    }

    /// The nickname the user has in `room`, or asked for while a join is still pending. `confirmedNickname(in:)` is
    /// the one the room confirmed as the user's.
    public func nickname(in room: BareJID) -> String? {
        state.withLock { $0.rooms[room]?.nickname }
    }

    /// The user's nickname in `room` once the room has confirmed it with the user's own presence. While a join waits
    /// for that presence, the nickname asked for may still be refused, rewritten, or held by another occupant.
    public func confirmedNickname(in room: BareJID) -> String? {
        state.withLock { $0.rooms[room]?.confirmedNickname }
    }

    /// The real address of the occupant with `nickname` in `room`, when the room reveals it to the user. Nil also for a
    /// room the user is not in, and for an occupant it does not know.
    public func realJID(ofOccupant nickname: String, in room: BareJID) -> BareJID? {
        state.withLock { $0.rooms[room]?.occupants[nickname]?.jid }
    }

    /// Whether the user is in `room`, or joining it.
    public func isInRoom(_ room: BareJID) -> Bool {
        state.withLock { $0.rooms[room] != nil }
    }

    /// The occupancy of every tracked room, including one whose join has not completed yet.
    public var roomOccupancies: [BareJID: RoomOccupancy] {
        state.withLock { $0.rooms.mapValues(\.occupancy) }
    }

    /// A snapshot of the tracked rooms and the sent invitations, seeding the module of the client that resumes this one's stream.
    public var resumeState: MUCResumeState {
        state.withLock { MUCResumeState(rooms: $0.rooms, pendingNickChanges: $0.pendingNickChanges, roomInfo: $0.knownRoomInfo, sentInvites: $0.sentInvites) }
    }

    /// Full JIDs (room + nickname) for all currently joined rooms.
    public var joinedRoomFullJIDs: [JID] {
        state.withLock { state in
            state.rooms.compactMap { room, roomState in
                guard let fullJID = FullJID(bareJID: room, resourcePart: roomState.nickname) else { return nil }
                return JID.full(fullJID)
            }
        }
    }

    /// Changes the user's nickname in a room. With `refusalWait`, it waits up to that long for the room's answer and
    /// throws the room's refusal, if any. It returns as soon as the room confirms the change. It also returns once
    /// the wait runs out or the connection drops, which leaves the outcome unknown. A nickname the room already
    /// confirmed as the user's asks for nothing.
    public func changeNickname(in room: BareJID, to newNickname: String, refusalWait: Duration? = nil) async throws {
        guard let context = state.withLock({ $0.context }) else { throw XMPPClientError.notConnected }
        let newNickname = try Self.normalizedNickname(newNickname)
        guard let fullJID = FullJID(bareJID: room, resourcePart: newNickname),
              state.withLock({ $0.rooms[room]?.confirmedNickname }) != newNickname else { return }
        let id = context.generateID()
        var presence = XMPPPresence(to: .full(fullJID), id: id)
        presenceModule?.decorate(&presence)
        guard let refusalWait else {
            try await context.sendStanza(presence)
            return
        }
        let key = RoomRequestKey(room: room, id: id, kind: .nicknameChange)
        try await sendRequest(presence, as: key, refusalWait: refusalWait, context: context)
    }

    // MARK: - Room Configuration (muc#owner)

    /// Retrieves the room configuration form.
    public func getRoomConfig(_ room: BareJID) async throws -> DataForm {
        guard let context = state.withLock({ $0.context }) else { return DataForm() }
        var iq = XMPPIQ(type: .get, to: .bare(room), id: context.generateID())
        let query = XMLElement(name: "query", namespace: XMPPNamespaces.mucOwner)
        iq.element.addChild(query)

        guard let result = try await context.sendIQ(iq), let form = result.child(named: "x", namespace: XMPPNamespaces.dataForms) else { return DataForm() }
        return parseDataForm(form)
    }

    /// Submits a room configuration form.
    public func submitRoomConfig(_ room: BareJID, fields: [DataFormField]) async throws {
        guard let context = state.withLock({ $0.context }) else { return }
        var iq = XMPPIQ(type: .set, to: .bare(room), id: context.generateID())
        var query = XMLElement(name: "query", namespace: XMPPNamespaces.mucOwner)
        let form = buildSubmitForm(fields)
        query.addChild(form)
        iq.element.addChild(query)
        _ = try await context.sendIQ(iq)
    }

    /// Accepts the default room configuration (instant room).
    public func acceptDefaultConfig(_ room: BareJID) async throws {
        try await submitRoomConfig(room, fields: [])
    }

    // MARK: - Voice Management

    public func setRole(nickname: String, in room: BareJID, to role: MUCRole, reason: String? = nil) async throws {
        guard let context = state.withLock({ $0.context }) else { return }
        // Normalize so the targeted `nick` matches the occupant's stored OpaqueString form (kick,
        // grantVoice, and revokeVoice all route through here).
        let nickname = try Self.normalizedNickname(nickname)
        var iq = XMPPIQ(type: .set, to: .bare(room), id: context.generateID())
        var query = XMLElement(name: "query", namespace: XMPPNamespaces.mucAdmin)
        var item = XMLElement(name: "item", attributes: ["nick": nickname, "role": role.rawValue])
        appendReason(reason, to: &item)
        query.addChild(item)
        iq.element.addChild(query)
        _ = try await context.sendIQ(iq)
    }

    /// Grants voice (participant role) to a visitor.
    public func grantVoice(nickname: String, in room: BareJID) async throws {
        try await setRole(nickname: nickname, in: room, to: .participant)
    }

    /// Revokes voice (visitor role) from a participant.
    public func revokeVoice(nickname: String, in room: BareJID) async throws {
        try await setRole(nickname: nickname, in: room, to: .visitor)
    }

    // MARK: - Affiliation Management

    /// Retrieves the affiliation list for a given affiliation.
    public func getAffiliationList(_ affiliation: MUCAffiliation, in room: BareJID) async throws -> [MUCAffiliationItem] {
        guard let context = state.withLock({ $0.context }) else { return [] }
        var iq = XMPPIQ(type: .get, to: .bare(room), id: context.generateID())
        var query = XMLElement(name: "query", namespace: XMPPNamespaces.mucAdmin)
        let item = XMLElement(name: "item", attributes: ["affiliation": affiliation.rawValue])
        query.addChild(item)
        iq.element.addChild(query)

        guard let result = try await context.sendIQ(iq) else { return [] }
        return result.children(named: "item").compactMap { MUCAffiliationItem.parse($0) }
    }

    public func setAffiliation(jid: BareJID, in room: BareJID, to affiliation: MUCAffiliation, reason: String? = nil) async throws {
        guard let context = state.withLock({ $0.context }) else { return }
        var iq = XMPPIQ(type: .set, to: .bare(room), id: context.generateID())
        var query = XMLElement(name: "query", namespace: XMPPNamespaces.mucAdmin)
        var item = XMLElement(name: "item", attributes: ["jid": jid.description, "affiliation": affiliation.rawValue])
        appendReason(reason, to: &item)
        query.addChild(item)
        iq.element.addChild(query)
        _ = try await context.sendIQ(iq)
    }

    // MARK: - Room Destruction

    /// Destroys a room (owner-only).
    public func destroyRoom(_ room: BareJID, reason: String? = nil, alternateVenue: BareJID? = nil) async throws {
        guard let context = state.withLock({ $0.context }) else { return }
        var iq = XMPPIQ(type: .set, to: .bare(room), id: context.generateID())
        var query = XMLElement(name: "query", namespace: XMPPNamespaces.mucOwner)
        var destroy = XMLElement(name: "destroy")
        if let alternateVenue {
            destroy.setAttribute("jid", value: alternateVenue.description)
        }
        appendReason(reason, to: &destroy)
        query.addChild(destroy)
        iq.element.addChild(query)
        _ = try await context.sendIQ(iq)
    }

    // MARK: - Self-Ping (XEP-0410)

    private func startSelfPing(for room: BareJID) {
        let interval = selfPingInterval
        let task = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: interval)
                } catch {
                    return
                }
                guard let self, !Task.isCancelled else { return }
                await performSelfPing(for: room)
            }
        }
        // Cancels the task this one replaces, or this one when the room is gone.
        let obsolete = state.withLock { state -> Task<Void, Never>? in
            guard state.rooms[room] != nil else { return task }
            return state.selfPingTasks.updateValue(task, forKey: room)
        }
        obsolete?.cancel()
    }

    private func performSelfPing(for room: BareJID) async {
        let (nickname, context, lastActivity) = state.withLock { state in
            (state.rooms[room]?.nickname, state.context, state.rooms[room]?.lastActivity)
        }
        guard let nickname, let context, let lastActivity else { return }

        let elapsed = ContinuousClock.now - lastActivity
        if elapsed < selfPingInterval {
            return
        }

        guard let fullJID = FullJID(bareJID: room, resourcePart: nickname) else { return }

        var pingIQ = XMPPIQ(type: .get, to: .full(fullJID), id: context.generateID())
        let pingChild = XMLElement(name: "ping", namespace: XMPPNamespaces.ping)
        pingIQ.element.addChild(pingChild)

        do {
            _ = try await context.sendIQ(pingIQ)
            // Success — still joined
            state.withLock { $0.rooms[room]?.lastActivity = .now }
        } catch let error as XMPPStanzaError {
            // A leave untracks the room and then cancels this loop, so either one makes the reply stale. After a rejoin
            // has tracked the room again, only the cancellation still shows it.
            guard !Task.isCancelled, state.withLock({ $0.rooms[room] != nil }) else { return }
            handleSelfPingError(error, room: room, nickname: nickname, context: context)
        } catch {
            // Timeout or network error — retry on next interval
            log.debug("Self-ping timeout for \(room): \(error)")
        }
    }

    private func handleSelfPingError(_ error: XMPPStanzaError, room: BareJID, nickname: String, context: ModuleContext) {
        switch error.condition {
        case .serviceUnavailable, .featureNotImplemented:
            // Server doesn't support ping but we're still joined
            state.withLock { $0.rooms[room]?.lastActivity = .now }
        case .itemNotFound:
            // Nickname changed or room configuration issue
            log.warning("Self-ping answered with item-not-found")
            log.debug("The room whose self-ping was answered with item-not-found is \(room)")
            context.emitEvent(.mucSelfPingFailed(room: room, reason: .nickChanged(nickname)))
        case .remoteServerNotFound, .remoteServerTimeout:
            // Transient — retry on next interval
            log.debug("Self-ping remote error for \(room): \(error.condition.rawValue)")
        case .notAcceptable,
             .badRequest, .conflict, .forbidden, .gone, .internalServerError,
             .jidMalformed, .notAllowed, .notAuthorized, .policyViolation,
             .recipientUnavailable, .redirect, .registrationRequired,
             .resourceConstraint, .subscriptionRequired, .undefinedCondition,
             .unexpectedRequest:
            // XEP-0410 §3.2: not-acceptable means not joined, and any other error probably does too.
            log.warning("Self-ping answered with \(error.condition.rawValue), so the room is no longer joined")
            log.debug("The room that is no longer joined is \(room)")
            context.emitEvent(.mucSelfPingFailed(room: room, reason: .notJoined))
        }
    }

    private func buildJoinPresence(
        room: BareJID,
        nickname: String,
        password: String?,
        history: RoomHistoryFetch = .initial,
        context: ModuleContext
    ) -> XMPPPresence {
        guard let fullJID = FullJID(bareJID: room, resourcePart: nickname) else {
            // Fallback: this shouldn't happen with valid nickname
            return XMPPPresence(to: .bare(room))
        }
        var presence = XMPPPresence(to: .full(fullJID), id: context.generateID())
        var mucElement = XMLElement(name: "x", namespace: XMPPNamespaces.muc)
        if let password {
            var passwordElement = XMLElement(name: "password")
            passwordElement.addText(password)
            mucElement.addChild(passwordElement)
        }
        switch history {
        case .initial:
            break
        case let .since(timestamp):
            let historyElement = XMLElement(name: "history", attributes: ["since": timestamp])
            mucElement.addChild(historyElement)
        case .skip:
            let historyElement = XMLElement(name: "history", attributes: ["maxchars": "0", "maxstanzas": "0"])
            mucElement.addChild(historyElement)
        }
        presence.element.addChild(mucElement)
        presenceModule?.decorate(&presence)
        return presence
    }

    private func appendReason(_ reason: String?, to item: inout XMLElement) {
        guard let reason else { return }
        var reasonElement = XMLElement(name: "reason")
        reasonElement.addText(reason)
        item.addChild(reasonElement)
    }

    private func parseStatusCodes(_ mucUser: XMLElement?) -> Set<Int> {
        guard let mucUser else { return [] }
        var codes = Set<Int>()
        for status in mucUser.children(named: "status") {
            if let codeStr = status.attribute("code"), let code = Int(codeStr) {
                codes.insert(code)
            }
        }
        return codes
    }
}
