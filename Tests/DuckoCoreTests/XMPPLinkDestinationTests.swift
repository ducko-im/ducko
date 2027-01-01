import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

private let address = "team@conference.example.com"
private let jid = BareJID(localPart: "team", domainPart: "conference.example.com")!
private let otherRoom = BareJID(localPart: "other", domainPart: "conference.example.com")!

/// Something an account knows, about the link's address unless its name says otherwise.
enum LinkFact: Sendable {
    case contact
    case directChat
    case occupantChat
    case otherRoom
    case otherBookmark
    case bookmark
    case autojoinBookmark
    /// A stored room the user left.
    case room
    case roomToRejoin
    /// A stored room that was marked destroyed while a rejoin was still stored.
    case destroyedRoom
    /// The rest are stored rooms of a connected account, all with a rejoin stored.
    case joinedRoom
    case refusedRoom
    case kickedFromRoom
}

/// The enabled accounts of a test, in their order in the account list.
enum LinkAccount: Int, Sendable {
    case first
    case second
}

/// A destination without the parts that don't vary with the accounts.
enum LinkOutcome: Sendable, Equatable {
    case personChat(LinkAccount)
    case roomChat(LinkAccount)
    case newChat
    case addContact(LinkAccount?)
    case joinRoom(LinkAccount?)
}

struct LinkCase: Sendable, CustomTestStringConvertible {
    let name: String
    /// What each enabled account knows, in the order of the account list.
    let facts: [[LinkFact]]
    var clickedIn: LinkAccount? = .second
    let outcome: LinkOutcome

    var testDescription: String {
        name
    }
}

@MainActor
private struct LinkFixture {
    let store = MockPersistenceStore()
    let environment: AppEnvironment
    let accountIDs: [UUID]

    init(_ facts: [[LinkFact]]) async throws {
        self.environment = AppEnvironment(store: store, transcripts: MockTranscriptStore(), credentialStore: NullCredentialStore())
        var accountIDs: [UUID] = []
        for index in facts.indices {
            let account = try Account(
                id: UUID(), jid: #require(BareJID.parse("user\(index)@example.com")), isEnabled: true, connectOnLaunch: false, createdAt: Date()
            )
            await store.addAccount(account)
            accountIDs.append(account.id)
        }
        self.accountIDs = accountIDs
        try await environment.accountService.loadAccounts()
        for (accountID, facts) in zip(accountIDs, facts) {
            for fact in facts {
                try await add(fact, to: accountID)
            }
        }
    }

    func id(_ account: LinkAccount) -> UUID {
        accountIDs[account.rawValue]
    }

    func disable(_ account: LinkAccount) async throws {
        try await environment.accountService.applySetting(.isEnabled(false), to: id(account))
    }

    func destination(of link: String, clickedIn account: LinkAccount? = nil) async throws -> XMPPLinkDestination? {
        try await environment.destination(of: #require(XMPPLink(link)), clickedIn: account.map(id))
    }

    /// The outcome of `link`. A chat is opened as the chat window does, to tell a person's from a room's.
    func outcome(of link: String, clickedIn clicked: LinkAccount?) async throws -> LinkOutcome? {
        switch try await destination(of: link, clickedIn: clicked) {
        case let .chat(address, accountID, _):
            let conversation = try await environment.chatService.openConversation(jidString: address, accountID: accountID)
            let opened = try #require(account(accountID))
            switch conversation.type {
            case .chat: return .personChat(opened)
            case .groupchat: return .roomChat(opened)
            }
        case .newChat: return .newChat
        case let .addContact(_, _, _, accountID): return .addContact(account(accountID))
        case let .joinRoom(_, _, _, accountID, _): return .joinRoom(account(accountID))
        case nil: return nil
        }
    }

    private func account(_ accountID: UUID?) -> LinkAccount? {
        accountIDs.firstIndex { $0 == accountID }.flatMap(LinkAccount.init(rawValue:))
    }

    private func add(_ fact: LinkFact, to accountID: UUID) async throws {
        switch fact {
        case .contact:
            try await store.upsertContact(
                Contact(id: UUID(), accountID: accountID, jid: jid, subscription: .both, groups: [], isBlocked: false, createdAt: Date())
            )
        case .directChat:
            await addConversation(accountID: accountID, type: .chat)
        case .occupantChat:
            await addConversation(accountID: accountID, type: .chat, occupantNickname: "bob")
        case .otherRoom:
            await addConversation(otherRoom, accountID: accountID, type: .groupchat)
        case .otherBookmark:
            setBookmark(RoomBookmark(jidString: otherRoom.description), accountID: accountID)
        case .bookmark:
            setBookmark(RoomBookmark(jidString: address, nickname: "bookmarked"), accountID: accountID)
        case .autojoinBookmark:
            setBookmark(RoomBookmark(jidString: address, autojoin: true, nickname: "bookmarked"), accountID: accountID)
        case .room:
            await addConversation(accountID: accountID, type: .groupchat)
        case .roomToRejoin:
            await addConversation(accountID: accountID, type: .groupchat, rejoinsOnConnect: true)
        case .destroyedRoom:
            let destruction = RoomDestruction(reason: nil, replacement: nil)
            await addConversation(accountID: accountID, type: .groupchat, rejoinsOnConnect: true, destruction: destruction)
        case .joinedRoom:
            try await addConnectedRoom(accountID: accountID)
            await environment.chatService.confirmJoin(of: jid, accountID: accountID)
        case .refusedRoom:
            try await addConnectedRoom(accountID: accountID)
            let error = XMPPStanzaError(errorType: .auth, condition: .notAuthorized)
            await environment.chatService.handleEvent(.roomJoinRefused(room: jid, nickname: "me", error: error), accountID: accountID)
        case .kickedFromRoom:
            try await addConnectedRoom(accountID: accountID)
            await environment.chatService.confirmJoin(of: jid, accountID: accountID)
            let own = RoomOccupant(nickname: "me", affiliation: .none, role: .none)
            let kicked = XMPPEvent.roomOccupantLeft(room: jid, occupant: own, reason: .kicked(actor: nil, reason: nil), isSelf: true)
            await environment.chatService.handleEvent(kicked, accountID: accountID)
        }
    }

    private func addConnectedRoom(accountID: UUID) async throws {
        environment.accountService.connectionStates[accountID] = try .connected(#require(FullJID.parse("me@example.com/ducko")))
        await addConversation(accountID: accountID, type: .groupchat, rejoinsOnConnect: true)
    }

    private func setBookmark(_ bookmark: RoomBookmark, accountID: UUID) {
        environment.bookmarksService.setBookmarksForTesting([bookmark], accountID: accountID)
    }

    private func addConversation(
        _ address: BareJID = jid, accountID: UUID, type: Conversation.ConversationType, occupantNickname: String? = nil,
        rejoinsOnConnect: Bool = false, destruction: RoomDestruction? = nil
    ) async {
        await store.addConversation(Conversation(
            id: UUID(), accountID: accountID, jid: address, type: type, isMuted: false, unreadCount: 0,
            roomNickname: type == .groupchat ? "stored" : nil, rejoinsOnConnect: rejoinsOnConnect, roomDestruction: destruction,
            occupantNickname: occupantNickname, createdAt: Date()
        ))
    }
}

enum XMPPLinkDestinationTests {
    @MainActor
    struct PlainAndMessageLinks {
        @Test(arguments: [
            LinkCase(name: "unknown address", facts: [[]], clickedIn: nil, outcome: .personChat(.first)),
            LinkCase(name: "contact", facts: [[.contact]], clickedIn: nil, outcome: .personChat(.first)),
            LinkCase(name: "direct chat", facts: [[.directChat]], clickedIn: nil, outcome: .personChat(.first)),
            LinkCase(name: "room that was left", facts: [[.room]], clickedIn: nil, outcome: .roomChat(.first)),
            LinkCase(name: "bookmark", facts: [[.bookmark]], clickedIn: nil, outcome: .joinRoom(.first)),
            LinkCase(name: "stored room on the same service", facts: [[.otherRoom]], clickedIn: nil, outcome: .joinRoom(.first)),
            LinkCase(name: "bookmark on the same service", facts: [[.otherBookmark]], clickedIn: nil, outcome: .joinRoom(.first)),
            LinkCase(name: "private chat with an occupant", facts: [[.occupantChat]], clickedIn: nil, outcome: .joinRoom(.first))
        ])
        func `one account opens what it knows the address as`(_ link: LinkCase) async throws {
            let fixture = try await LinkFixture(link.facts)

            let plain = try await fixture.outcome(of: "xmpp:\(address)", clickedIn: link.clickedIn)

            #expect(plain == link.outcome)
        }

        @Test(arguments: [
            LinkCase(name: "contact over the clicked chat's stored chat", facts: [[.contact], [.directChat]], outcome: .personChat(.first)),
            LinkCase(name: "stored chat over a bookmark", facts: [[.directChat], [.bookmark]], outcome: .personChat(.first)),
            LinkCase(name: "stored room over a bookmark", facts: [[.room], [.bookmark]], outcome: .roomChat(.first)),
            LinkCase(name: "bookmark over a known service", facts: [[.bookmark], [.otherRoom]], outcome: .joinRoom(.first)),
            LinkCase(name: "clicked account for a service the other knows", facts: [[.otherRoom], []], outcome: .joinRoom(.second)),
            LinkCase(name: "clicked account among contacts", facts: [[.contact], [.contact]], outcome: .personChat(.second)),
            LinkCase(name: "clicked account among stored chats", facts: [[.directChat], [.room]], outcome: .roomChat(.second)),
            LinkCase(name: "clicked account among bookmarks", facts: [[.bookmark], [.bookmark]], outcome: .joinRoom(.second)),
            LinkCase(name: "clicked account when none knows the address", facts: [[], []], outcome: .personChat(.second)),
            LinkCase(name: "first account among contacts, from elsewhere", facts: [[.contact], [.contact]], clickedIn: nil, outcome: .personChat(.first)),
            LinkCase(name: "nobody knows the address, from elsewhere", facts: [[], []], clickedIn: nil, outcome: .newChat),
            LinkCase(name: "known service, from elsewhere", facts: [[], [.otherBookmark]], clickedIn: nil, outcome: .joinRoom(nil))
        ])
        func `of two accounts the one that knows the address best is used`(_ link: LinkCase) async throws {
            let fixture = try await LinkFixture(link.facts)

            let message = try await fixture.outcome(of: "xmpp:\(address)?message;body=Hi", clickedIn: link.clickedIn)

            #expect(message == link.outcome)
        }

        @Test func `the body goes along as the draft`() async throws {
            let link = "xmpp:\(address)?message;body=Hi"
            let draft = RedactedText("Hi")

            let stranger = try await LinkFixture([[]])
            #expect(try await stranger.destination(of: link) == .chat(address: address, accountID: stranger.id(.first), draft: draft))

            let strangerToTwo = try await LinkFixture([[], []])
            #expect(try await strangerToTwo.destination(of: link) == .newChat(address: address, draft: draft))

            let bookmarked = try await LinkFixture([[.bookmark]])
            let expected = XMPPLinkDestination.joinRoom(
                address: address, nickname: "bookmarked", password: nil, accountID: bookmarked.id(.first), draft: draft
            )
            #expect(try await bookmarked.destination(of: link) == expected)
        }
    }

    @MainActor
    struct JoinLinks {
        @Test(arguments: [
            LinkCase(name: "unknown room", facts: [[]], clickedIn: nil, outcome: .joinRoom(.first)),
            LinkCase(name: "joined", facts: [[.joinedRoom]], clickedIn: nil, outcome: .roomChat(.first)),
            LinkCase(name: "rejoined on connect", facts: [[.roomToRejoin]], clickedIn: nil, outcome: .roomChat(.first)),
            LinkCase(name: "stored, with an auto-join bookmark", facts: [[.room, .autojoinBookmark]], clickedIn: nil, outcome: .roomChat(.first)),
            LinkCase(name: "stored, with a bookmark without auto-join", facts: [[.room, .bookmark]], clickedIn: nil, outcome: .joinRoom(.first)),
            LinkCase(name: "auto-join bookmark without a stored room", facts: [[.autojoinBookmark]], clickedIn: nil, outcome: .joinRoom(.first)),
            LinkCase(name: "left", facts: [[.room]], clickedIn: nil, outcome: .joinRoom(.first)),
            LinkCase(name: "refused", facts: [[.refusedRoom]], clickedIn: nil, outcome: .joinRoom(.first)),
            LinkCase(name: "removed", facts: [[.kickedFromRoom, .autojoinBookmark]], clickedIn: nil, outcome: .joinRoom(.first)),
            LinkCase(name: "destroyed", facts: [[.destroyedRoom, .autojoinBookmark]], clickedIn: nil, outcome: .joinRoom(.first)),
            LinkCase(name: "private chat with an occupant", facts: [[.occupantChat, .autojoinBookmark]], clickedIn: nil, outcome: .joinRoom(.first))
        ])
        func `one account opens the chat only of a room the user is in or gets back into`(_ link: LinkCase) async throws {
            let fixture = try await LinkFixture(link.facts)

            #expect(try await fixture.outcome(of: "xmpp:\(address)?join", clickedIn: link.clickedIn) == link.outcome)
        }

        @Test(arguments: [
            LinkCase(name: "being in the room over the clicked chat's stored room", facts: [[.joinedRoom], [.room]], outcome: .roomChat(.first)),
            LinkCase(name: "stored room over a bookmark", facts: [[.room], [.bookmark]], outcome: .joinRoom(.first)),
            LinkCase(name: "bookmark over a contact", facts: [[.bookmark], [.contact, .directChat]], outcome: .joinRoom(.first)),
            LinkCase(name: "clicked account over a contact", facts: [[.contact, .directChat], []], outcome: .joinRoom(.second)),
            LinkCase(name: "clicked account among rooms the user is in", facts: [[.joinedRoom], [.joinedRoom]], outcome: .roomChat(.second)),
            LinkCase(name: "clicked account among stored rooms", facts: [[.room], [.room]], outcome: .joinRoom(.second)),
            LinkCase(name: "clicked account among bookmarks", facts: [[.bookmark], [.bookmark]], outcome: .joinRoom(.second)),
            LinkCase(name: "nobody knows the room, from elsewhere", facts: [[], []], clickedIn: nil, outcome: .joinRoom(nil))
        ])
        func `of two accounts the one closest to the room is used`(_ link: LinkCase) async throws {
            let fixture = try await LinkFixture(link.facts)

            #expect(try await fixture.outcome(of: "xmpp:\(address)?join", clickedIn: link.clickedIn) == link.outcome)
        }

        @Test(arguments: [
            ([LinkFact.room, .bookmark], "stored"),
            ([.bookmark], "bookmarked"),
            ([], nil)
        ] as [([LinkFact], String?)])
        func `the form gets the link's password and the nickname Ducko knows`(_ facts: [LinkFact], _ nickname: String?) async throws {
            let fixture = try await LinkFixture([facts])

            let destination = try await fixture.destination(of: "xmpp:\(address)?join;password=abc")

            #expect(destination == .joinRoom(
                address: address, nickname: nickname, password: RedactedText("abc"), accountID: fixture.id(.first), draft: nil
            ))
        }

        @Test func `a room being joined opens its chat, and working that out sends nothing`() async throws {
            let harness = await ActionHarness(answeringDiscoOf: [jid])
            try await harness.connect()
            try await harness.awaitSignInPass()
            try await harness.environment.chatService.joinRoom(jid: jid, nickname: "alice", accountID: harness.accountID)
            _ = try await sentStanza(on: harness.transport, matching: isJoin(of: jid))
            #expect(harness.membership(of: jid) == .joining)
            let sent = await harness.transport.sentBytes.count

            let join = try await harness.environment.destination(of: #require(XMPPLink("xmpp:\(address)?join")), clickedIn: nil)
            for link in ["xmpp:stranger@example.org", "xmpp:stranger@example.org?subscribe", "xmpp:hall@rooms.example.org?join"] {
                #expect(try await harness.environment.destination(of: #require(XMPPLink(link)), clickedIn: nil) != nil)
            }

            #expect(join == .chat(address: address, accountID: harness.accountID, draft: nil))
            #expect(await harness.transport.sentBytes.count == sent)
            await harness.close()
        }
    }

    @MainActor
    struct ContactLinks {
        @Test(arguments: [
            LinkCase(name: "unknown address", facts: [[]], clickedIn: nil, outcome: .addContact(.first)),
            LinkCase(name: "contact", facts: [[.contact]], clickedIn: nil, outcome: .personChat(.first)),
            LinkCase(name: "stored chat with someone who is no contact", facts: [[.directChat]], clickedIn: nil, outcome: .addContact(.first)),
            LinkCase(name: "contact over the clicked chat's stored chat", facts: [[.contact], [.directChat]], outcome: .personChat(.first)),
            LinkCase(name: "stored chat over the clicked account", facts: [[.directChat], []], outcome: .addContact(.first)),
            LinkCase(name: "rooms and bookmarks don't count", facts: [[.joinedRoom, .bookmark, .occupantChat], []], outcome: .addContact(.second)),
            LinkCase(name: "clicked account among contacts", facts: [[.contact], [.contact]], outcome: .personChat(.second)),
            LinkCase(name: "clicked account among stored chats", facts: [[.directChat], [.directChat]], outcome: .addContact(.second)),
            LinkCase(name: "nobody knows the address, from elsewhere", facts: [[], []], clickedIn: nil, outcome: .addContact(nil))
        ])
        func `only a contact's chat opens`(_ link: LinkCase) async throws {
            let fixture = try await LinkFixture(link.facts)

            #expect(try await fixture.outcome(of: "xmpp:\(address)?roster", clickedIn: link.clickedIn) == link.outcome)
        }

        @Test func `the form gets the link's name and group`() async throws {
            let fixture = try await LinkFixture([[]])

            let destination = try await fixture.destination(of: "xmpp:\(address)?roster;name=Team;group=Work")

            #expect(destination == .addContact(address: address, name: "Team", group: "Work", accountID: fixture.id(.first)))
        }
    }

    @MainActor
    struct EnabledAccounts {
        nonisolated static let links = ["xmpp:\(address)", "xmpp:\(address)?join", "xmpp:\(address)?roster"]

        @Test(arguments: links)
        func `a disabled account is never used, whatever it knows`(_ link: String) async throws {
            let fixture = try await LinkFixture([[], [.contact, .roomToRejoin, .bookmark]])
            try await fixture.disable(.second)
            let first = fixture.id(.first)

            let destination = try await fixture.destination(of: link, clickedIn: .second)

            let expected: [XMPPLinkDestination] = [
                .chat(address: address, accountID: first, draft: nil),
                .joinRoom(address: address, nickname: nil, password: nil, accountID: first, draft: nil),
                .addContact(address: address, name: nil, group: nil, accountID: first)
            ]
            #expect(try destination == expected[#require(Self.links.firstIndex(of: link))])
        }

        @Test(arguments: links)
        func `nothing opens while every account is disabled`(_ link: String) async throws {
            let fixture = try await LinkFixture([[.contact, .roomToRejoin]])
            try await fixture.disable(.first)

            #expect(try await fixture.destination(of: link, clickedIn: .first) == nil)
        }

        @Test func `an account disabled while its chats are read is not used`() async throws {
            let fixture = try await LinkFixture([[], [.contact]])
            let entered = AsyncSemaphore()
            let release = AsyncSemaphore()
            await fixture.store.installFetchConversationsGate(entered: entered, release: release)

            let opening = Task { try await fixture.destination(of: "xmpp:\(address)", clickedIn: .second) }
            try #require(try await boundedOutcome(timeout: arrivalTimeout) { await entered.wait() } != nil, "The stored chats were not read")
            try await fixture.disable(.second)
            await release.signal()

            #expect(try await opening.value == .chat(address: address, accountID: fixture.id(.first), draft: nil))
        }

        @Test func `a failed read counts as knowing nothing`() async throws {
            let fixture = try await LinkFixture([[.contact, .roomToRejoin]])
            await fixture.store.setFetchContactsError(MockPersistenceStore.RosterFailure.injected)
            await fixture.store.setFetchConversationsError(MockPersistenceStore.RosterFailure.injected)

            let destination = try await fixture.destination(of: "xmpp:\(address)?join")

            #expect(destination == .joinRoom(address: address, nickname: nil, password: nil, accountID: fixture.id(.first), draft: nil))
        }
    }
}
