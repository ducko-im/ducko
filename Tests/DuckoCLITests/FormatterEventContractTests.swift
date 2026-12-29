import DuckoCore
import DuckoXMPP
import Foundation
import Testing
@testable import DuckoCLI

struct FormatterEventContractTests {
    private let accountID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    private let peer = BareJID.parse("alice@example.com")!

    private func reaction(from sender: FullJID, type: XMPPMessage.MessageType) -> XMPPMessage {
        var message = XMPPMessage(type: type)
        message.from = .full(sender)
        return message
    }

    @Test func `event categories retain exact text ANSI and JSON envelopes`() throws {
        let full = try #require(FullJID.parse("alice@example.com/laptop"))
        let room = try #require(BareJID.parse("room@conference.example.com"))
        let occupant = try #require(FullJID.parse("room@conference.example.com/alice"))
        let account = accountID.uuidString
        let reset = "\u{001B}[0m"
        let refusal = "Sign-in refused: the server offers only a sign-in that sends the password, which this account does not allow"
        let cases: [EventExpectation] = [
            .init(.streamResumed(full), "stream resumed as alice@example.com/laptop", "\u{001B}[32mstream resumed as alice@example.com/laptop\(reset)",
                  ["type": "stream_resumed", "jid": full.description, "account": account]),
            .init(.authenticationFailed(AuthenticationFailure(kind: .temporary, message: "later")),
                  "authentication failed: later", "\u{001B}[31mauthentication failed: later\(reset)",
                  ["type": "authentication_failed", "kind": "temporary", "message": "later", "account": account]),
            .init(.disconnected(.setupFailed(XMPPClientError.timeout)),
                  "disconnected: The server did not respond in time", "\u{001B}[31mdisconnected: The server did not respond in time\(reset)",
                  ["type": "disconnected", "reason": "setup_failed", "message": "The server did not respond in time", "account": account]),
            .init(.plainSignInRefused, refusal, "\u{001B}[31m\(refusal)\(reset)",
                  ["type": "sign_in_refused", "reason": "plain_not_allowed", "message": refusal, "account": account]),
            .init(.presenceSubscriptionApproved(from: peer), "Subscription approved by alice@example.com", "\u{001B}[32m✓ Subscription approved by alice@example.com\(reset)",
                  ["type": "subscription_approved", "from": peer.description]),
            .init(.presenceSubscriptionRevoked(from: peer), "Subscription revoked by alice@example.com", "\u{001B}[33m✗ Subscription revoked by alice@example.com\(reset)",
                  ["type": "subscription_revoked", "from": peer.description]),
            .init(.messageAcknowledged(messageID: "m1"), nil, nil, ["type": "server_ack", "message_id": "m1", "account": account]),
            .init(.messageRetracted(originalID: "m1", from: .full(full), messageType: .chat), "[retracted] message retracted by alice@example.com (id: m1)", "\u{001B}[2m⊘ message retracted by alice@example.com (id: m1)\(reset)",
                  ["type": "message_retracted", "original_id": "m1", "from": peer.description, "message_type": "chat", "account": account]),
            .init(.messageCorrected(originalID: "m1", newBody: "fixed", replyFallbackRange: nil, from: .full(occupant), messageType: .groupchat), "message corrected by alice: fixed", "\u{001B}[33mmessage corrected by alice: fixed\(reset)",
                  ["type": "message_corrected", "original_id": "m1", "new_body": "fixed", "from": room.description, "nickname": "alice", "message_type": "groupchat", "account": account]),
            // A retraction in a room's private chat comes from the occupant too.
            .init(.messageRetracted(originalID: "m1", from: .full(occupant), messageType: .chat, roomAuthor: RoomAuthorIdentity(roomSupportsOccupantIDs: nil)),
                  "[retracted] message retracted by alice (id: m1)", "\u{001B}[2m⊘ message retracted by alice (id: m1)\(reset)",
                  ["type": "message_retracted", "original_id": "m1", "from": room.description, "nickname": "alice", "message_type": "chat", "account": account]),
            .init(.messageReacted(targetID: "m1", emojis: ["👍", "🎉"], message: reaction(from: full, type: .chat)), "reaction by alice@example.com (id: m1): 👍 🎉", "\u{001B}[2mreaction by alice@example.com (id: m1): 👍 🎉\(reset)",
                  ["type": "message_reacted", "original_id": "m1", "emojis": "👍 🎉", "from": peer.description, "message_type": "chat", "account": account]),
            .init(.messageReacted(targetID: "m1", emojis: [], message: reaction(from: occupant, type: .groupchat)), "reactions removed by alice (id: m1)", "\u{001B}[2mreactions removed by alice (id: m1)\(reset)",
                  ["type": "message_reacted", "original_id": "m1", "emojis": "", "from": room.description, "nickname": "alice", "message_type": "groupchat", "account": account]),
            .init(.messageModerated(originalID: "m1", moderator: "mod", room: room, reason: "reason"), "[moderated] message moderated by mod in room@conference.example.com (id: m1): reason", "\u{001B}[2m⊘ message moderated by mod in room@conference.example.com (id: m1): reason\(reset)",
                  ["type": "message_moderated", "original_id": "m1", "moderator": "mod", "room": room.description, "reason": "reason", "account": account]),
            .init(.jingleFileTransferCompleted(sid: "transfer", offerID: "offer", transport: .ibb), "Transfer completed: transfer — IBB", "\u{001B}[32m✅ Transfer completed: transfer — IBB\(reset)",
                  ["type": "jingle_transfer_completed", "sid": "transfer", "offer_id": "offer", "transport": "ibb", "account": account]),
            .init(.omemoSessionEstablished(jid: peer, deviceID: 12, version: .omemo2, identityKey: [0, 0xAB, 0xFF], consumedPreKeyID: 7), "OMEMO session established with alice@example.com device 12 (OMEMO 2)", "\u{001B}[32mOMEMO session established with alice@example.com device 12 (OMEMO 2)\(reset)",
                  ["type": "omemo_session_established", "jid": peer.description, "device_id": "12", "version": "omemo2", "fingerprint": "00abff", "account": account]),
            .init(.omemoSetupChanged(.complete), "OMEMO: this device's encryption setup is complete",
                  "\u{001B}[32mOMEMO: this device's encryption setup is complete\(reset)",
                  ["type": "omemo_setup", "status": "complete", "account": account]),
            .init(.omemoSetupChanged(.incomplete), "OMEMO: this device's encryption setup is incomplete; encrypted replies may not reach it",
                  "\u{001B}[33mOMEMO: this device's encryption setup is incomplete; encrypted replies may not reach it\(reset)",
                  ["type": "omemo_setup", "status": "incomplete", "account": account]),
            .init(.omemoSetupChanged(.refused(.forbidden)), "OMEMO: the server refused this device's encryption keys: \(XMPPStanzaError.Condition.forbidden.displayText)",
                  "\u{001B}[33mOMEMO: the server refused this device's encryption keys: \(XMPPStanzaError.Condition.forbidden.displayText)\(reset)",
                  ["type": "omemo_setup", "status": "refused", "condition": "forbidden", "account": account])
        ]
        try expectFormats(cases)
    }

    @Test func `room membership events retain exact text ANSI and JSON envelopes`() throws {
        let room = try #require(BareJID.parse("room@conference.example.com"))
        let account = accountID.uuidString
        let reset = "\u{001B}[0m"
        let cases: [EventExpectation] = [
            .init(.roomJoinRefused(room: room, nickname: "alice", error: XMPPStanzaError(errorType: .cancel, condition: .registrationRequired)),
                  "error: room@conference.example.com: Refused: members only",
                  "\u{001B}[31merror: room@conference.example.com: Refused: members only\(reset)",
                  ["type": "room_join_refused", "room": room.description, "condition": "registration-required", "account": account]),
            .init(.roomJoinRefused(room: room, nickname: "alice", error: XMPPStanzaError(errorType: .cancel, condition: .forbidden, text: "Spam")),
                  "error: room@conference.example.com: Refused: Spam",
                  "\u{001B}[31merror: room@conference.example.com: Refused: Spam\(reset)",
                  ["type": "room_join_refused", "room": room.description, "condition": "forbidden", "text": "Spam", "account": account]),
            .init(.roomInviteBounced(room: room, invitee: peer, error: XMPPStanzaError(errorType: .cancel, condition: .serviceUnavailable)),
                  "error: alice@example.com could not be invited to room@conference.example.com: The service is unavailable",
                  "\u{001B}[31merror: alice@example.com could not be invited to room@conference.example.com: The service is unavailable\(reset)",
                  ["type": "room_invite_bounced", "room": room.description, "jid": peer.description, "condition": "service-unavailable", "account": account]),
            .init(.roomOccupantLeft(room: room, occupant: RoomOccupant(nickname: "bob", affiliation: .none, role: .none), reason: .kicked(actor: "alice", reason: "spam"), isSelf: false),
                  "room@conference.example.com: bob was kicked by alice: spam",
                  "\u{001B}[33mroom@conference.example.com: bob was kicked by alice: spam\(reset)",
                  ["type": "room_occupant_left", "room": room.description, "nickname": "bob", "leave_reason": "kicked", "moderator": "alice", "reason_text": "spam", "account": account]),
            // A reason with a line break stays on one line in human output, and as the room gave it in JSON.
            .init(.roomOccupantLeft(room: room, occupant: RoomOccupant(nickname: "bob", affiliation: .none, role: .none), reason: .banned(actor: "alice", reason: "Spam\nerror: forged line"), isSelf: false),
                  "room@conference.example.com: bob was banned by alice: Spam error: forged line",
                  "\u{001B}[33mroom@conference.example.com: bob was banned by alice: Spam error: forged line\(reset)",
                  ["type": "room_occupant_left", "room": room.description, "nickname": "bob", "leave_reason": "banned", "moderator": "alice", "reason_text": "Spam\nerror: forged line", "account": account]),
            .init(.roomOccupantLeft(room: room, occupant: RoomOccupant(nickname: "bob", affiliation: .none, role: .none), reason: .kicked(actor: "alice", reason: "Off topic\nerror: forged line"), isSelf: false),
                  "room@conference.example.com: bob was kicked by alice: Off topic error: forged line",
                  "\u{001B}[33mroom@conference.example.com: bob was kicked by alice: Off topic error: forged line\(reset)",
                  ["type": "room_occupant_left", "room": room.description, "nickname": "bob", "leave_reason": "kicked", "moderator": "alice", "reason_text": "Off topic\nerror: forged line", "account": account]),
            // The moderator's nickname is the room's text too.
            .init(.roomOccupantLeft(room: room, occupant: RoomOccupant(nickname: "bob", affiliation: .none, role: .none), reason: .kicked(actor: "Mod\nerror: forged line", reason: nil), isSelf: false),
                  "room@conference.example.com: bob was kicked by Mod error: forged line",
                  "\u{001B}[33mroom@conference.example.com: bob was kicked by Mod error: forged line\(reset)",
                  ["type": "room_occupant_left", "room": room.description, "nickname": "bob", "leave_reason": "kicked", "moderator": "Mod\nerror: forged line", "account": account]),
            .init(.roomOccupantLeft(room: room, occupant: RoomOccupant(nickname: "bob", affiliation: .none, role: .none), reason: .affiliationChanged(actor: "owner", reason: "  "), isSelf: false),
                  "room@conference.example.com: bob was removed (affiliation change) by owner",
                  "\u{001B}[33mroom@conference.example.com: bob was removed (affiliation change) by owner\(reset)",
                  ["type": "room_occupant_left", "room": room.description, "nickname": "bob", "leave_reason": "affiliation_changed", "moderator": "owner", "reason_text": "  ", "account": account])
        ]
        try expectFormats(cases)
    }

    @Test func `text a room gives stays on one line in human output and as the room gave it in JSON`() throws {
        let room = try #require(BareJID.parse("room@conference.example.com"))
        let setter = try #require(FullJID.parse("room@conference.example.com/bob"))
        let account = accountID.uuidString
        let reset = "\u{001B}[0m"
        let forged = "\nerror: forged line"
        try expectFormats([
            .init(.messageModerated(originalID: "m1", moderator: "mod\(forged)", room: room, reason: "Spam\(forged)"),
                  "[moderated] message moderated by mod error: forged line in room@conference.example.com (id: m1): Spam error: forged line",
                  "\u{001B}[2m⊘ message moderated by mod error: forged line in room@conference.example.com (id: m1): Spam error: forged line\(reset)",
                  ["type": "message_moderated", "original_id": "m1", "moderator": "mod\(forged)", "room": room.description, "reason": "Spam\(forged)", "account": account]),
            // The message id is the room's text as well, and a blank moderator is left out as a blank actor is.
            .init(.messageModerated(originalID: "m1\(forged)", moderator: " \n ", room: room, reason: nil),
                  "[moderated] message moderated in room@conference.example.com (id: m1 error: forged line)",
                  "\u{001B}[2m⊘ message moderated in room@conference.example.com (id: m1 error: forged line)\(reset)",
                  ["type": "message_moderated", "original_id": "m1\(forged)", "moderator": " \n ", "room": room.description, "account": account]),
            // A blank message id is left out of human output too.
            .init(.messageModerated(originalID: " ", moderator: "mod", room: room, reason: nil),
                  "[moderated] message moderated by mod in room@conference.example.com",
                  "\u{001B}[2m⊘ message moderated by mod in room@conference.example.com\(reset)",
                  ["type": "message_moderated", "original_id": " ", "moderator": "mod", "room": room.description, "account": account]),
            // A room retraction names the occupant who retracted.
            .init(.messageRetracted(originalID: "m1\(forged)", from: .full(setter), messageType: .groupchat),
                  "[retracted] message retracted by bob (id: m1 error: forged line)",
                  "\u{001B}[2m⊘ message retracted by bob (id: m1 error: forged line)\(reset)",
                  ["type": "message_retracted", "original_id": "m1\(forged)", "from": room.description, "nickname": "bob", "message_type": "groupchat", "account": account]),
            .init(.roomJoined(room: room, occupancy: RoomOccupancy(nickname: "alice", occupants: [], subject: "Standup\(forged)"), isNewlyCreated: false),
                  "Joined room@conference.example.com as alice (0 participants) — topic: Standup error: forged line",
                  "\u{001B}[32mJoined \u{001B}[1mroom@conference.example.com\(reset)\u{001B}[32m as alice (0 participants)\(reset) \u{001B}[2m— topic: Standup error: forged line\(reset)",
                  ["type": "room_joined", "room": room.description, "nickname": "alice", "participants": "0", "subject": "Standup\(forged)", "account": account]),
            .init(.roomDestroyed(room: room, reason: "Closed\(forged)", alternateVenue: nil),
                  "Room room@conference.example.com was destroyed (Closed error: forged line)",
                  "\u{001B}[31mRoom room@conference.example.com was destroyed\(reset) \u{001B}[2m(Closed error: forged line)\(reset)",
                  ["type": "room_destroyed", "room": room.description, "reason": "Closed\(forged)", "account": account]),
            .init(.roomInviteReceived(RoomInvite(room: room, from: .bare(peer), reason: "Join us\(forged)")),
                  "Room invite: alice@example.com invites you to room@conference.example.com (Join us error: forged line)",
                  "\u{001B}[33mRoom invite: alice@example.com invites you to \u{001B}[1mroom@conference.example.com\(reset)\u{001B}[33m (Join us error: forged line)\(reset)",
                  ["type": "room_invite", "room": room.description, "from": peer.description, "reason": "Join us\(forged)", "account": account]),
            .init(.roomInviteBounced(room: room, invitee: peer, error: XMPPStanzaError(errorType: .cancel, condition: .itemNotFound, text: "No such user\(forged)")),
                  "error: alice@example.com could not be invited to room@conference.example.com: No such user error: forged line",
                  "\u{001B}[31merror: alice@example.com could not be invited to room@conference.example.com: No such user error: forged line\(reset)",
                  ["type": "room_invite_bounced", "room": room.description, "jid": peer.description, "condition": "item-not-found", "text": "No such user\(forged)", "account": account]),
            // A room that hides real addresses relays an invitation from the inviter's occupant address.
            .init(.roomInviteReceived(RoomInvite(room: room, from: .full(setter))),
                  "Room invite: bob invites you to room@conference.example.com",
                  "\u{001B}[33mRoom invite: bob invites you to \u{001B}[1mroom@conference.example.com\(reset)",
                  ["type": "room_invite", "room": room.description, "from": room.description, "nickname": "bob", "account": account]),
            .init(.roomSubjectChanged(room: room, subject: "Standup\(forged)", setter: .full(setter)),
                  "room@conference.example.com: topic changed by bob: Standup error: forged line",
                  "\u{001B}[33mroom@conference.example.com: topic changed by bob: Standup error: forged line\(reset)",
                  ["type": "room_subject_changed", "room": room.description, "subject": "Standup\(forged)", "setter": room.description, "nickname": "bob", "account": account])
        ])
    }

    @Test(arguments: ["\n", "\r", "\r\n", "\u{2028}", "\u{0085}"])
    func `text a peer or server gives stays on one line in human output and as it was given in JSON`(lineBreak: String) throws {
        let device = try #require(FullJID.parse("alice@example.com/laptop"))
        let raw = "A\(lineBreak)error: forged line"
        let refusal = XMPPStanzaError(errorType: .cancel, condition: .notAcceptable, text: raw)
        let named: [XMPPEvent] = [
            .authenticationFailed(AuthenticationFailure(kind: .other, message: raw)),
            .disconnected(.streamError(.conflict, text: raw)),
            .disconnected(.connectionLost(raw)),
            .disconnected(.redirect(host: raw, port: 5222)),
            .disconnected(.setupFailed(refusal)),
            .deliveryReceiptReceived(messageID: raw, from: .full(device)),
            .chatMarkerReceived(messageID: raw, type: .displayed, from: .full(device)),
            .messageError(messageID: "m1", from: .full(device), error: refusal),
            .jingleFileTransferReceived(JingleFileOffer(offerID: "offer", sid: "s1", from: device, fileName: raw, fileSize: 1)),
            .jingleFileTransferProgress(sid: raw, offerID: "offer", bytesTransferred: 1, totalBytes: 2, bytesPerSecond: nil),
            .jingleFileTransferCompleted(sid: raw, offerID: "offer", transport: .ibb),
            .jingleFileTransferFailed(sid: raw, offerID: "offer", reason: .cancel)
        ]
        // A link's file name also loses the characters a file name cannot hold, so only its line is checked.
        let link = XMPPEvent.oobIQOfferReceived(OOBIQOffer(offerID: "offer", id: "iq1", from: .full(device), url: "https://example.com/\(raw)", desc: nil))
        for event in named + [link] {
            for human in [PlainFormatter().formatEvent(event, accountID: accountID), ANSIFormatter().formatEvent(event, accountID: accountID)] {
                // A progress line starts with a carriage return, which redraws it in place.
                let line = try String(#require(human).trimmingPrefix("\r"))
                #expect(line.allSatisfy { !$0.isNewline }, "\(line)")
                if case .oobIQOfferReceived = event { continue }
                #expect(line.contains("A error: forged line"), "\(line)")
            }
            let output = try #require(JSONFormatter().formatEvent(event, accountID: accountID))
            let json = try JSONDecoder().decode([String: String].self, from: Data(output.utf8))
            #expect(json.values.contains { $0.contains(raw) }, "\(output)")
        }
    }

    @Test func `a bookmark's name stays on one line in human output and as the server keeps it in JSON`() throws {
        let bookmark = RoomBookmark(jidString: "room@conference.example.com", name: "Team\nerror: forged line")
        #expect(PlainFormatter().formatBookmark(bookmark) == "Team error: forged line (room@conference.example.com)")
        #expect(ANSIFormatter().formatBookmark(bookmark) == "\u{001B}[1mTeam error: forged line\u{001B}[0m (room@conference.example.com)")
        let json = try JSONDecoder().decode([String: String].self, from: Data(JSONFormatter().formatBookmark(bookmark).utf8))
        #expect(json["name"] == "Team\nerror: forged line")
    }

    @Test(arguments: ["\n", "\u{2028}"])
    func `a contact's name stays on one line in human output and as it is stored in JSON`(lineBreak: String) throws {
        let raw = "Bob\(lineBreak)error: forged line"
        let named = Contact(id: UUID(), accountID: UUID(), jid: peer, name: raw, subscription: .both, groups: [], isBlocked: false, createdAt: Date())
        var aliased = named
        aliased.name = nil
        aliased.localAlias = raw

        for contact in [named, aliased] {
            #expect(PlainFormatter().formatContactWithPresence(contact, presence: nil, idleSince: nil, conversation: nil) == "[ ] Bob error: forged line (alice@example.com) [both]")
            let ansi = ANSIFormatter().formatContactWithPresence(contact, presence: nil, idleSince: nil, conversation: nil)
            #expect(ansi.contains("\u{001B}[1mBob error: forged line\u{001B}[0m (alice@example.com)"))
        }
        func json(_ contact: Contact) throws -> [String: String] {
            try JSONDecoder().decode([String: String].self, from: Data(JSONFormatter().formatContactWithPresence(contact, presence: nil, idleSince: nil, conversation: nil).utf8))
        }
        #expect(try json(named)["name"] == raw)
        #expect(try json(aliased)["local_alias"] == raw)
    }

    @Test(arguments: [("Friends\nerror: forged line", "Friends error: forged line"), ("\n", "")])
    func `a group's heading stays on one line in human output and as it is stored in JSON`(name: String, heading: String) throws {
        let group = ContactGroup(id: name, name: name, contacts: [])

        #expect(PlainFormatter().formatGroupHeader(group) == "--- \(heading) (0) ---")
        #expect(ANSIFormatter().formatGroupHeader(group) == "\u{001B}[1m--- \(heading) (0) ---\u{001B}[0m")
        let json = try JSONDecoder().decode([String: String].self, from: Data(JSONFormatter().formatGroupHeader(group).utf8))
        #expect(json["name"] == name)
    }

    @Test func `every formatter gives a contact's idle time`() throws {
        let contact = Contact(id: UUID(), accountID: UUID(), jid: peer, subscription: .both, groups: [], isBlocked: false, createdAt: Date())
        let idleSince = Date(timeIntervalSinceNow: -12 * 60 - 30)
        let time = try #require(IdleTime(since: idleSince)).shortText

        #expect(PlainFormatter().formatContactWithPresence(contact, presence: .away, idleSince: idleSince, conversation: nil).hasSuffix("[both] idle \(time)"))
        #expect(ANSIFormatter().formatContactWithPresence(contact, presence: .away, idleSince: idleSince, conversation: nil).hasSuffix(" idle \(time)"))
        let json = JSONFormatter().formatContactWithPresence(contact, presence: .away, idleSince: idleSince, conversation: nil)
        let record = try JSONDecoder().decode([String: String].self, from: Data(json.utf8))
        #expect(record["idle_since"] == JSONFormatter().formatTimestamp(idleSince))
    }

    @Test(arguments: [false, true])
    func `a contact's pinned, muted and blocked markers show in every format`(isMarked: Bool) throws {
        let accountID = UUID()
        let contact = Contact(id: UUID(), accountID: accountID, jid: peer, subscription: .both, groups: [], isBlocked: isMarked, createdAt: Date())
        let chat = Conversation(
            id: UUID(), accountID: accountID, jid: peer, type: .chat, pinPosition: isMarked ? 0 : nil, isMuted: isMarked, unreadCount: 0, createdAt: Date()
        )
        let markers = isMarked ? " [pinned] [muted] [blocked]" : ""
        let dimMarkers = isMarked ? ["pinned", "muted", "blocked"].map { " \u{001B}[2m[\($0)]\u{001B}[0m" }.joined() : ""

        #expect(PlainFormatter().formatContactWithPresence(contact, presence: nil, idleSince: nil, conversation: chat) == "[ ] alice@example.com (alice@example.com) [both]\(markers)")
        #expect(ANSIFormatter().formatContactWithPresence(contact, presence: nil, idleSince: nil, conversation: chat).hasSuffix("[both]\u{001B}[0m\(dimMarkers)"))
        let json = try JSONDecoder().decode([String: String].self, from: Data(JSONFormatter().formatContactWithPresence(contact, presence: nil, idleSince: nil, conversation: chat).utf8))
        let flag = isMarked ? "true" : "false"
        #expect(json["pinned"] == flag)
        #expect(json["muted"] == flag)
        #expect(json["blocked"] == flag)
    }

    @Test func `a listed room shows its name, address and markers in every format`() throws {
        let room = try Conversation(
            id: UUID(), accountID: UUID(), jid: #require(BareJID.parse("room@conference.example.com")), type: .groupchat,
            displayName: "Team", pinPosition: 0, isMuted: true, unreadCount: 0, createdAt: Date()
        )

        #expect(PlainFormatter().formatListedRoom(room) == "Team (room@conference.example.com) [pinned] [muted]")
        #expect(ANSIFormatter().formatListedRoom(room) == "\u{001B}[1mTeam\u{001B}[0m (room@conference.example.com) \u{001B}[2m[pinned]\u{001B}[0m \u{001B}[2m[muted]\u{001B}[0m")
        let json = try JSONDecoder().decode([String: String].self, from: Data(JSONFormatter().formatListedRoom(room).utf8))
        #expect(json == ["type": "listed_room", "jid": "room@conference.example.com", "name": "Team", "pinned": "true", "muted": "true"])
    }

    @Test func `pin and mute results reuse the listing's keys in JSON`() throws {
        let results: [(CLICommandResult, [String: String])] = [
            (.pinned(jid: "a@example.com", pinned: true), ["action": "set_pinned", "jid": "a@example.com", "pinned": "true", "message": "Pinned a@example.com."]),
            (.pinned(jid: "a@example.com", pinned: false), ["action": "set_pinned", "jid": "a@example.com", "pinned": "false", "message": "Unpinned a@example.com."]),
            (.muted(jid: "a@example.com", muted: true), ["action": "set_muted", "jid": "a@example.com", "muted": "true", "message": "Muted a@example.com."]),
            (.pinMoved(jid: "a@example.com", direction: .down), ["action": "move_pin", "jid": "a@example.com", "direction": "down", "message": "Moved a@example.com down."])
        ]
        for (result, fields) in results {
            #expect(PlainFormatter().formatCommandResult(result) == fields["message"])
            #expect(ANSIFormatter().formatCommandResult(result) == fields["message"])
            let json = try JSONDecoder().decode([String: String].self, from: Data(JSONFormatter().formatCommandResult(result).utf8))
            #expect(json == fields.merging(["type": "command_result"]) { $1 })
        }
    }

    @Test func `a device list and a session name their OMEMO version in every format`() throws {
        let account = accountID.uuidString
        let reset = "\u{001B}[0m"
        try expectFormats([
            .init(.omemoDeviceListReceived(jid: peer, devices: [12, 34], version: .omemo2), "OMEMO devices for alice@example.com (OMEMO 2): 12, 34",
                  "\u{001B}[2mOMEMO devices for alice@example.com (OMEMO 2): 12, 34\(reset)",
                  ["type": "omemo_device_list", "jid": peer.description, "devices": "12,34", "version": "omemo2", "account": account]),
            .init(.omemoDeviceListReceived(jid: peer, devices: [56], version: .legacy), "OMEMO devices for alice@example.com (legacy): 56",
                  "\u{001B}[2mOMEMO devices for alice@example.com (legacy): 56\(reset)",
                  ["type": "omemo_device_list", "jid": peer.description, "devices": "56", "version": "legacy", "account": account]),
            .init(.omemoSessionEstablished(jid: peer, deviceID: 56, version: .legacy, identityKey: [0xAB], consumedPreKeyID: nil),
                  "OMEMO session established with alice@example.com device 56 (legacy)",
                  "\u{001B}[32mOMEMO session established with alice@example.com device 56 (legacy)\(reset)",
                  ["type": "omemo_session_established", "jid": peer.description, "device_id": "56", "version": "legacy", "fingerprint": "05ab", "account": account])
        ])
    }

    @Test func `a refused password reads as such while a refused token keeps the server's text`() throws {
        let account = accountID.uuidString
        let reset = "\u{001B}[0m"
        try expectFormats([
            .init(
                .authenticationFailed(AuthenticationFailure(kind: .credentialsRejected, message: "denied", serverCondition: "not-authorized")),
                "authentication failed: the password is wrong", "\u{001B}[31mauthentication failed: the password is wrong\(reset)",
                ["type": "authentication_failed", "kind": "credentials_rejected", "condition": "not-authorized", "message": "denied", "account": account]
            ),
            .init(
                .authenticationFailed(AuthenticationFailure(kind: .credentialsRejected, message: "unknown-user", serverCondition: "unknown-user")),
                "authentication failed: there's no such account on this server",
                "\u{001B}[31mauthentication failed: there's no such account on this server\(reset)",
                ["type": "authentication_failed", "kind": "credentials_rejected", "condition": "unknown-user", "message": "unknown-user", "account": account]
            ),
            .init(
                .authenticationFailed(
                    AuthenticationFailure(kind: .credentialsRejected, message: "Token expired", serverCondition: "not-authorized", rejectedBearerToken: true)
                ),
                "authentication failed: Token expired", "\u{001B}[31mauthentication failed: Token expired\(reset)",
                ["type": "authentication_failed", "kind": "credentials_rejected", "condition": "not-authorized", "message": "Token expired", "account": account]
            )
        ])
    }

    @Test func `browser sign-in failures carry their own kind`() throws {
        let account = accountID.uuidString
        let reset = "\u{001B}[0m"
        try expectFormats([
            .init(.authenticationFailed(AuthenticationFailure(kind: .browserSignInOnly, message: "browser only")),
                  "authentication failed: browser only", "\u{001B}[31mauthentication failed: browser only\(reset)",
                  ["type": "authentication_failed", "kind": "browser_sign_in_only", "message": "browser only", "account": account]),
            .init(.authenticationFailed(AuthenticationFailure(kind: .accountMismatch, message: "other account")),
                  "authentication failed: other account", "\u{001B}[31mauthentication failed: other account\(reset)",
                  ["type": "authentication_failed", "kind": "account_mismatch", "message": "other account", "account": account])
        ])
    }

    @Test func `transfer progress carries the rate and time left only once they are known`() throws {
        let account = accountID.uuidString
        let reset = "\u{001B}[0m"
        let bar = String(repeating: "\u{2588}", count: 10) + String(repeating: "\u{2591}", count: 10)
        try expectFormats([
            .init(.jingleFileTransferProgress(sid: "transfer", offerID: "offer", bytesTransferred: 5_000_000, totalBytes: 10_000_000, bytesPerSecond: nil),
                  "transfer (10 MB): transferring 50%", "\r\u{001B}[36mtransfer\(reset) (10 MB) \u{001B}[32m\(bar)\(reset) transferring 50%",
                  ["type": "jingle_transfer_progress", "sid": "transfer", "offer_id": "offer", "progress": "50", "bytes_transferred": "5000000", "total_bytes": "10000000", "account": account]),
            .init(.jingleFileTransferProgress(sid: "transfer", offerID: "offer", bytesTransferred: 5_000_000, totalBytes: 10_000_000, bytesPerSecond: 250_000),
                  "transfer (10 MB): transferring 50% · 250 kB/s · 20 sec left",
                  "\r\u{001B}[36mtransfer\(reset) (10 MB) \u{001B}[32m\(bar)\(reset) transferring 50% · 250 kB/s · 20 sec left",
                  ["type": "jingle_transfer_progress", "sid": "transfer", "offer_id": "offer", "progress": "50", "bytes_transferred": "5000000", "total_bytes": "10000000",
                   "bytes_per_second": "250000", "seconds_remaining": "20", "account": account])
        ])
    }

    private func expectFormats(_ cases: [EventExpectation]) throws {
        for item in cases {
            #expect(PlainFormatter().formatEvent(item.event, accountID: accountID) == item.plain)
            #expect(ANSIFormatter().formatEvent(item.event, accountID: accountID) == item.ansi)
            let output = try #require(JSONFormatter().formatEvent(item.event, accountID: accountID))
            expectSnakeCaseKeys(output)
            let actual = try JSONDecoder().decode([String: String].self, from: Data(output.utf8))
            #expect(actual == item.json)
        }
    }

    @Test func `ignored events stay silent in every formatter`() throws {
        let device = try #require(FullJID.parse("alice@example.com/laptop"))
        // A retraction's body is only the fallback for clients that cannot retract.
        var retraction = XMPPMessage(type: .chat, to: .bare(peer), id: "r1")
        retraction.from = .full(device)
        retraction.body = "This person attempted to retract a previous message, but it's unsupported by your client."
        retraction.element.addChild(DuckoXMPP.XMLElement(name: "retract", namespace: XMPPNamespaces.messageRetract, attributes: ["id": "m1"]))
        // So is the body of reactions, when it is marked as their fallback.
        var reaction = XMPPMessage(type: .chat, to: .bare(peer), id: "r2")
        reaction.from = .full(device)
        reaction.element.addChild(MessageReactions(to: "m1", emojis: ["👍"]).element)
        var reactionWithFallback = reaction
        reactionWithFallback.body = "> hello\n👍"
        reactionWithFallback.element.addChild(FallbackIndication(for: XMPPNamespaces.reactions).element)
        // An encrypted message's body and links are outside its encryption. It prints once stored, through
        // `formatEncryptedMessage`.
        var omemo = XMPPMessage(type: .chat, to: .bare(peer), id: "e1")
        omemo.from = .full(device)
        omemo.element.addChild(DuckoXMPP.XMLElement(name: "encrypted", namespace: XMPPNamespaces.omemo))
        var link = DuckoXMPP.XMLElement(name: "x", namespace: XMPPNamespaces.oob)
        link.setChildText(named: "url", to: "https://example.com/file.png")
        omemo.element.addChild(link)
        var otherMethod = XMPPMessage(type: .chat, to: .bare(peer), id: "e2")
        otherMethod.from = .full(device)
        otherMethod.body = "fallback"
        otherMethod.element.addChild(DuckoXMPP.XMLElement(name: "encryption", namespace: XMPPNamespaces.eme, attributes: ["namespace": "urn:xmpp:otr:0"]))
        // An error can repeat the text that failed.
        var failure = XMPPMessage(type: .error, to: .full(device), id: "f1")
        failure.from = .bare(peer)
        failure.body = "hello"
        let events: [XMPPEvent] = [
            .messageCarbonReceived(ForwardedMessage(message: failure, timestamp: nil)),
            .messageCarbonReceived(ForwardedMessage(message: retraction, timestamp: nil)),
            .messageCarbonSent(ForwardedMessage(message: retraction, timestamp: nil)),
            .messageCarbonReceived(ForwardedMessage(message: reaction, timestamp: nil)),
            .messageCarbonReceived(ForwardedMessage(message: reactionWithFallback, timestamp: nil)),
            .messageCarbonSent(ForwardedMessage(message: reactionWithFallback, timestamp: nil)),
            .messageCarbonReceived(ForwardedMessage(message: omemo, timestamp: nil)),
            .messageCarbonSent(ForwardedMessage(message: omemo, timestamp: nil)),
            .messageCarbonReceived(ForwardedMessage(message: otherMethod, timestamp: nil)),
            .rosterUpdated(RosterUpdate(receipt: 1, origin: .initial, contents: .snapshot([]), version: nil)),
            .chatStateChanged(from: .bare(peer), state: .composing, messageType: .chat),
            .pepItemsPublished(from: peer, node: "node", items: []),
            .pepItemsRetracted(from: peer, node: "node", itemIDs: ["id"]),
            .vcardAvatarHashReceived(from: .bare(peer), hash: "hash"),
            .callSessionChanged(.ended(sid: "call", .byPeer(nil))),
            .blockListLoaded([.bare(peer), .full(device)]), .contactBlocked(.full(device)), .contactUnblocked(.bare(peer)),
            .mucSelfPingFailed(room: peer, reason: .notJoined),
            .omemoSessionAdvanced(jid: peer, deviceID: 12),
            // Printed once stored, through `formatEncryptedMessage`, so a copy already stored prints nothing.
            .omemoEncryptedMessageReceived(message: XMPPMessage(type: .chat, id: "m1"), outcome: .undecryptable(.notForThisDevice))
        ]
        for event in events {
            #expect(PlainFormatter().formatEvent(event, accountID: accountID) == nil)
            #expect(ANSIFormatter().formatEvent(event, accountID: accountID) == nil)
            #expect(JSONFormatter().formatEvent(event, accountID: accountID) == nil)
        }
    }

    @Test(arguments: ["incoming", "carbonReceived", "carbonSent", "room", "private"])
    func `message origins retain exact payload and the time the message was sent`(origin: String) throws {
        let full = try #require(FullJID.parse("room@conference.example.com/alice"))
        let stamp = "2000-01-01T00:00:00Z"
        var message = XMPPMessage(type: origin == "room" ? .groupchat : .chat)
        message.from = .full(full)
        message.to = .bare(peer)
        message.body = "hello"
        // Live messages carry the delay of the account's server, or of the room for room messages; carbons their own.
        let stamper = origin == "room" ? full.bareJID.description : peer.domainPart
        message.element.addChild(DuckoXMPP.XMLElement(name: "delay", namespace: XMPPNamespaces.delay, attributes: ["from": stamper, "stamp": stamp]))
        let forwarded = ForwardedMessage(message: message, timestamp: stamp)
        let event: XMPPEvent
        var json = ["type": "message", "direction": "incoming", "body": "hello", "account": accountID.uuidString]
        let human: String
        let color: String
        switch origin {
        case "carbonReceived":
            event = .messageCarbonReceived(forwarded)
            json["from"] = full.bareJID.description
            json["carbon"] = "true"
            human = "<- room@conference.example.com: hello [carbon]"
            color = "32"
        case "carbonSent":
            event = .messageCarbonSent(forwarded)
            json["to"] = peer.description
            json["direction"] = "outgoing"
            json["carbon"] = "true"
            human = "-> alice@example.com: hello [carbon]"
            color = "36"
        case "room", "private":
            event = origin == "room" ? .roomMessageReceived(message) : .mucPrivateMessageReceived(message)
            json["type"] = origin == "room" ? "room_message" : "muc_private_message"
            json["room"] = full.bareJID.description
            json["nickname"] = "alice"
            human = origin == "room" ? "<- room@conference.example.com/alice: hello" : "<- [PM] room@conference.example.com/alice: hello"
            color = origin == "room" ? "32" : "36"
        default:
            event = .messageReceived(message)
            json["from"] = full.bareJID.description
            human = "<- room@conference.example.com: hello"
            color = "32"
        }
        try expectMessage(
            { $0.formatEvent(event, accountID: accountID) }, json: json, human: human, color: color, sentAt: Date(timeIntervalSince1970: 946_684_800)
        )
    }

    /// A message about a call, as it arrives and as each format tells of it.
    struct CallCase: Sendable, CustomTestStringConvertible {
        enum Origin {
            case incoming, carbonReceived, carbonSent
        }

        let action: CallMessage.Action
        let origin: Origin
        let text: String
        let json: [String: String]

        init(_ action: CallMessage.Action, _ origin: Origin, _ text: String, _ json: [String: String]) {
            self.action = action
            self.origin = origin
            self.text = text
            self.json = json
        }

        var testDescription: String {
            "\(action) \(origin)"
        }
    }

    private static let callCases: [CallCase] = [
        .init(.propose([.audio]), .incoming, "Incoming audio call (id: c1) — /decline-call to decline", ["type": "call_proposed", "media": "audio"]),
        .init(.propose([.audio, .video]), .carbonReceived, "Incoming video call (id: c1) — /decline-call to decline [carbon]", ["type": "call_proposed", "media": "audio,video"]),
        .init(.propose([.audio]), .carbonSent, "Calling from another device (audio) (id: c1) [carbon]", ["type": "call_proposed", "media": "audio"]),
        .init(.ringing, .carbonReceived, "Ringing (id: c1) [carbon]", ["type": "call_ringing"]),
        .init(.ringing, .carbonSent, "Ringing on another device (id: c1) [carbon]", ["type": "call_ringing"]),
        .init(.proceed, .carbonReceived, "Answered (id: c1) [carbon]", ["type": "call_answered"]),
        .init(.proceed, .carbonSent, "Answered on another device (id: c1) [carbon]", ["type": "call_answered"]),
        .init(.reject(nil), .carbonReceived, "Declined (id: c1) [carbon]", ["type": "call_declined"]),
        .init(.reject(CallEndReason(.busy, text: "In a\nmeeting")), .carbonReceived, "Busy: In a meeting (id: c1) [carbon]",
              ["type": "call_declined", "reason": "busy", "reason_text": "In a\nmeeting"]),
        .init(.reject(CallEndReason(.decline)), .carbonSent, "Declined on another device (id: c1) [carbon]", ["type": "call_declined", "reason": "decline"]),
        .init(.reject(CallEndReason(.busy)), .carbonSent, "Busy on another device (id: c1) [carbon]", ["type": "call_declined", "reason": "busy"]),
        .init(.reject(CallEndReason(.expired), isTieBreak: true), .carbonSent, "Merged with the call the other way (id: c1) [carbon]",
              ["type": "call_declined", "reason": "expired", "tie_break": "true"]),
        .init(.reject(CallEndReason(.expired)), .carbonReceived, "Replaced by a newer call (id: c1) [carbon]", ["type": "call_declined", "reason": "expired"]),
        .init(.retract(CallEndReason(.cancel)), .incoming, "Stopped calling (id: c1)", ["type": "call_cancelled", "reason": "cancel"]),
        .init(.retract(CallEndReason(.cancel)), .carbonSent, "Canceled on another device (id: c1) [carbon]", ["type": "call_cancelled", "reason": "cancel"]),
        .init(.retract(CallEndReason(.expired), isTieBreak: true), .incoming, "Merged with the call the other way (id: c1)",
              ["type": "call_cancelled", "reason": "expired", "tie_break": "true"]),
        .init(.finish(CallEndReason(.success)), .carbonReceived, "Call ended (id: c1) [carbon]", ["type": "call_ended", "reason": "success"]),
        .init(.finish(CallEndReason(.success)), .carbonSent, "Call ended on another device (id: c1) [carbon]", ["type": "call_ended", "reason": "success"])
    ]

    @Test(arguments: callCases)
    func `a message about a call tells what happened on which side`(callCase: CallCase) throws {
        let stamp = "2000-01-01T00:00:00Z"
        let user = try #require(BareJID.parse("me@example.com"))
        let isOutgoing = callCase.origin == .carbonSent
        var message = CallMessage(id: "c1", action: callCase.action).message(to: .bare(isOutgoing ? peer : user), stanzaID: "s1")
        message.from = .bare(isOutgoing ? user : peer)
        // Text for clients that know no calls, which none of the formats repeats.
        message.body = "Call"
        message.element.addChild(DuckoXMPP.XMLElement(name: "delay", namespace: XMPPNamespaces.delay, attributes: ["from": "example.com", "stamp": stamp]))
        let event: XMPPEvent = switch callCase.origin {
        case .incoming: .messageReceived(message)
        case .carbonReceived: .messageCarbonReceived(ForwardedMessage(message: message, timestamp: stamp))
        case .carbonSent: .messageCarbonSent(ForwardedMessage(message: message, timestamp: stamp))
        }
        var json = callCase.json.merging(["call_id": "c1", isOutgoing ? "to" : "from": peer.description, "account": accountID.uuidString]) { $1 }
        json["direction"] = isOutgoing ? "outgoing" : "incoming"
        if callCase.origin != .incoming { json["carbon"] = "true" }

        try expectMessage(
            { $0.formatEvent(event, accountID: accountID) }, json: json, human: "\(isOutgoing ? "->" : "<-") \(peer): \(callCase.text)",
            color: isOutgoing ? "36" : "32", sentAt: Date(timeIntervalSince1970: 946_684_800)
        )
    }

    enum EncryptedCase: CaseIterable {
        case chat, untrustedDevice, undecryptable, otherMethod, room, privateRoom
    }

    @Test(arguments: EncryptedCase.allCases)
    func `encrypted messages print as they are stored, marked encrypted and from an untrusted device, a room's as a room line`(
        kind: EncryptedCase
    ) throws {
        let room = try #require(BareJID.parse("room@conference.example.com"))
        let reason: UndecryptableReason? = switch kind {
        case .undecryptable: .notForThisDevice
        case .otherMethod: .otherMethod(name: "OpenPGP for XMPP")
        case .chat, .untrustedDevice, .room, .privateRoom: nil
        }
        let isFromUntrustedDevice = kind == .untrustedDevice
        let isRoom = kind == .room || kind == .privateRoom
        let message = ChatMessage(
            id: UUID(), conversationID: UUID(), stanzaID: "m1", fromJID: isRoom ? "bob" : peer.description, body: reason == nil ? "hello" : "",
            timestamp: Date(), isOutgoing: false, isDelivered: false, isEdited: false, type: kind == .room ? "groupchat" : "chat",
            isEncrypted: true, isUndecryptable: reason != nil, undecryptableReason: reason, isFromUntrustedDevice: isFromUntrustedDevice
        )
        let conversation = Conversation(
            id: message.conversationID, accountID: accountID, jid: isRoom ? room : peer, type: kind == .room ? .groupchat : .chat,
            isMuted: false, unreadCount: 0, occupantNickname: kind == .privateRoom ? "bob" : nil, createdAt: Date()
        )
        var json = ["direction": "incoming", "body": message.body, "encrypted": "true", "account": accountID.uuidString]
        switch kind {
        case .room: json.merge(["type": "room_message", "room": room.description, "nickname": "bob"]) { $1 }
        case .privateRoom: json.merge(["type": "muc_private_message", "room": room.description, "nickname": "bob"]) { $1 }
        case .chat, .untrustedDevice, .undecryptable, .otherMethod: json.merge(["type": "message", "from": peer.description]) { $1 }
        }
        if isFromUntrustedDevice {
            json["untrusted_device"] = "true"
        }
        if let reason {
            json["undecryptable"] = "true"
            json["notice"] = reason.text
        }
        let sender = switch kind {
        case .room: "<- room@conference.example.com/bob: "
        case .privateRoom: "<- [PM] room@conference.example.com/bob: "
        case .chat, .untrustedDevice, .undecryptable, .otherMethod: "<- \(peer): "
        }
        try expectMessage(
            { $0.formatEncryptedMessage(message, in: conversation, accountID: accountID) }, json: json,
            human: sender + (reason.map { "error: \($0.text)" } ?? "hello") + " [encrypted]" + (isFromUntrustedDevice ? " [untrusted device]" : ""),
            color: "32", ansiHuman: sender + (reason.map { "\u{001B}[31merror: \($0.text)" } ?? "hello"),
            ansiTail: " \u{001B}[32m\u{001B}[2m[encrypted]\u{001B}[0m" + (isFromUntrustedDevice ? " \u{001B}[33m[untrusted device]\u{001B}[0m" : "")
        )
    }

    enum AmendmentKind: CaseIterable {
        case correction, retraction, reaction
    }

    @Test(arguments: AmendmentKind.allCases)
    func `a correction, retraction or reaction from an untrusted device is marked as a message from one is`(kind: AmendmentKind) throws {
        let from = JID.bare(peer)
        var reaction = XMPPMessage(type: .chat, to: from, id: "x1")
        reaction.from = from
        let event: XMPPEvent = switch kind {
        case .correction: .messageCorrected(originalID: "m1", newBody: "fixed", replyFallbackRange: nil, from: from, messageType: .chat)
        case .retraction: .messageRetracted(originalID: "m1", from: from, messageType: .chat)
        case .reaction: .messageReacted(targetID: "m1", emojis: ["👍"], message: reaction, roomAuthor: nil)
        }
        func line(_ formatter: some CLIFormatter, marked: Bool) throws -> String {
            let line = formatter.formatEvent(event, isFromUntrustedDevice: marked, accountID: accountID)
            return try #require(line)
        }
        func record(marked: Bool) throws -> [String: String] {
            try JSONDecoder().decode([String: String].self, from: Data(line(JSONFormatter(), marked: marked).utf8))
        }

        #expect(try line(PlainFormatter(), marked: true) == line(PlainFormatter(), marked: false) + " [untrusted device]")
        #expect(try line(ANSIFormatter(), marked: true) == line(ANSIFormatter(), marked: false) + " \u{001B}[33m[untrusted device]\u{001B}[0m")
        let unmarked = try record(marked: false)
        #expect(unmarked["untrusted_device"] == nil)
        #expect(try record(marked: true) == unmarked.merging(["untrusted_device": "true"]) { $1 })
    }

    private func expectMessage(
        _ format: (any CLIFormatter) -> String?, json: [String: String], human: String, color: String,
        ansiHuman: String? = nil, ansiTail: String = "", sentAt: Date? = nil
    ) throws {
        let before = sentAt ?? Date().addingTimeInterval(-1)
        let plain = try #require(format(PlainFormatter()))
        let ansi = try #require(format(ANSIFormatter()))
        let encoded = try #require(format(JSONFormatter()))
        let after = sentAt ?? Date()
        expectSnakeCaseKeys(encoded)
        var actual = try JSONDecoder().decode([String: String].self, from: Data(encoded.utf8))
        let timestamp = try #require(actual["timestamp"])
        actual["timestamp"] = nil
        try expectTimestamp(timestamp, between: before, and: after)
        #expect(actual == json)
        let plainEnd = try #require(plain.firstIndex(of: "]"))
        try expectTimestamp(String(plain[plain.index(after: plain.startIndex) ..< plainEnd]), between: before, and: after)
        #expect(String(plain[plain.index(after: plainEnd)...]) == " \(human)")
        let ansiPrefix = "\u{001B}[2m["
        #expect(ansi.hasPrefix(ansiPrefix))
        let content = ansi.dropFirst(ansiPrefix.count)
        let ansiEnd = try #require(content.firstIndex(of: "]"))
        try expectTimestamp(String(content[..<ansiEnd]), between: before, and: after)
        #expect(String(content[content.index(after: ansiEnd)...]) == "\u{001B}[0m \u{001B}[\(color)m\(ansiHuman ?? human)\u{001B}[0m\(ansiTail)")
    }

    private func expectTimestamp(_ value: String, between before: Date, and after: Date) throws {
        let formatter = ISO8601DateFormatter()
        if value.contains(".") { formatter.formatOptions.insert(.withFractionalSeconds) }
        let date = try #require(formatter.date(from: value))
        #expect(date >= before && date <= after)
    }
}

private struct EventExpectation {
    let event: XMPPEvent
    let plain: String?
    let ansi: String?
    let json: [String: String]

    init(_ event: XMPPEvent, _ plain: String?, _ ansi: String?, _ json: [String: String]) {
        self.event = event
        self.plain = plain
        self.ansi = ansi
        self.json = json
    }
}
