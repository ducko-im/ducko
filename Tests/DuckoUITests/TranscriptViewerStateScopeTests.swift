import DuckoTestSupport
import DuckoXMPP
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoUI

@MainActor
struct TranscriptViewerStateScopeTests {
    private struct Fixture {
        let state: TranscriptViewerState
        let store: MockPersistenceStore
        let transcripts: MockTranscriptStore
    }

    private static func makeFixture() async throws -> Fixture {
        let store = MockPersistenceStore()
        let transcripts = MockTranscriptStore()
        let environment = AppEnvironment(
            store: store,
            transcripts: transcripts,
            credentialStore: NullCredentialStore()
        )
        return Fixture(
            state: TranscriptViewerState(environment: environment),
            store: store,
            transcripts: transcripts
        )
    }

    private static func conversation(id: UUID = UUID(), accountID: UUID, jid: String) throws -> Conversation {
        try Conversation(
            id: id,
            accountID: accountID,
            jid: #require(BareJID.parse(jid)),
            type: .chat,
            isMuted: false,
            unreadCount: 0,
            createdAt: Date()
        )
    }

    private static func message(conversationID: UUID, body: String, timestamp: Date) -> ChatMessage {
        ChatMessage(
            id: UUID(),
            conversationID: conversationID,
            fromJID: "bob@example.com",
            body: body,
            timestamp: timestamp,
            isOutgoing: false,
            isDelivered: true,
            isEdited: false,
            type: "chat"
        )
    }

    @Test func `applyScope resolves by conversation id and loads the latest day's messages`() async throws {
        let fixture = try await Self.makeFixture()
        let conv = try Self.conversation(accountID: UUID(), jid: "bob@example.com")
        await fixture.store.addConversation(conv)
        await fixture.transcripts.addMessage(Self.message(conversationID: conv.id, body: "hi", timestamp: Date()))

        let request = TranscriptScope().request(ConversationRef(conversation: conv))
        await fixture.state.applyScope(request)

        #expect(fixture.state.selection == .conversation(conv.id))
        #expect(fixture.state.selectedDay != nil)
        #expect(fixture.state.messages.count == 1)
    }

    @Test func `applyScope refreshes the conversation list so a conversation created after load still resolves`() async throws {
        let fixture = try await Self.makeFixture()
        // The viewer opened with no conversations (load() ran before this chat existed),
        // so allConversations is empty — the History re-scope path must refresh first.
        #expect(fixture.state.allConversations.isEmpty)

        let conv = try Self.conversation(accountID: UUID(), jid: "carol@example.com")
        await fixture.store.addConversation(conv)
        await fixture.transcripts.addMessage(Self.message(conversationID: conv.id, body: "later", timestamp: Date()))

        let request = TranscriptScope().request(ConversationRef(conversation: conv))
        await fixture.state.applyScope(request)

        #expect(fixture.state.selection == .conversation(conv.id))
        #expect(fixture.state.messages.count == 1)
    }

    @Test func `applyScope leaves selection unchanged when no conversation matches`() async throws {
        let fixture = try await Self.makeFixture()
        let present = try Self.conversation(accountID: UUID(), jid: "bob@example.com")
        await fixture.store.addConversation(present)

        // Request a different conversation that the store never knows about.
        let absent = try Self.conversation(accountID: UUID(), jid: "ghost@example.com")
        let request = TranscriptScope().request(ConversationRef(conversation: absent))
        await fixture.state.applyScope(request)

        #expect(fixture.state.selection == nil)
        #expect(fixture.state.messages.isEmpty)
    }
}

extension TranscriptViewerStateScopeTests {
    @MainActor
    private struct RaceFixture {
        let gates: TranscriptReadGates
        let store: GatedTranscriptPersistenceStore
        let transcripts: GatedTranscriptStore
        let state: TranscriptViewerState
        let first: Conversation
        let second: Conversation
        let older = Date(timeIntervalSince1970: 1_700_006_400)
        let latest = Date(timeIntervalSince1970: 1_700_092_800)

        init() throws {
            let gates = TranscriptReadGates()
            self.gates = gates
            let store = GatedTranscriptPersistenceStore(gates: gates)
            self.store = store
            let transcripts = GatedTranscriptStore(gates: gates)
            self.transcripts = transcripts
            self.state = TranscriptViewerState(environment: AppEnvironment(store: store, transcripts: transcripts, credentialStore: NullCredentialStore()))
            self.first = try conversation(accountID: UUID(), jid: "first@example.com")
            self.second = try conversation(accountID: UUID(), jid: "second@example.com")
        }

        func seed() async {
            await store.mock.addConversation(first)
            await store.mock.addConversation(second)
            for conversation in [first, second] {
                await transcripts.mock.addMessage(message(conversationID: conversation.id, body: "alpha", timestamp: older))
                await transcripts.mock.addMessage(message(conversationID: conversation.id, body: "beta", timestamp: latest))
            }
        }

        func day(_ date: Date, of conversation: Conversation) -> TranscriptDay {
            TranscriptDay(conversationID: conversation.id, date: date)
        }

        func select(_ conversation: Conversation?) async {
            await state.select(conversation.map { .conversation($0.id) })?.value
        }

        func selectDay(_ date: Date?, of conversation: Conversation) async {
            await state.selectDay(date.map { day($0, of: conversation) })?.value
        }

        func assertSelected(_ conversation: Conversation, on date: Date) {
            #expect(state.selection == .conversation(conversation.id))
            #expect(state.selectedDay == day(date, of: conversation))
            #expect(state.days == [day(latest, of: conversation), day(older, of: conversation)])
            #expect(state.messages.count == 1)
            #expect(state.messages.allSatisfy { $0.conversationID == conversation.id && $0.timestamp == date })
            #expect(Set(state.positions.keys) == Set(state.messages.map(\.id)))
        }

        func scope(_ conversation: Conversation, generation: Int = 1) -> ScopeRequest {
            ScopeRequest(generation: generation, ref: ConversationRef(conversation: conversation))
        }
    }

    @Test func `a day is shown from its first message`() async throws {
        let fixture = try RaceFixture()
        await fixture.seed()
        await fixture.select(fixture.first)
        let list = StandInTranscriptList(attachedTo: fixture.state.scroller)

        await fixture.selectDay(fixture.older, of: fixture.first)

        // Once when the day before is taken away, and once when this day's messages are in.
        #expect(list.settledPositions == [.oldest, .oldest])
    }

    @Test func `a day shows the timeline notes written on it`() async throws {
        let fixture = try RaceFixture()
        await fixture.seed()
        let note = TimelineNote(
            conversationID: fixture.first.id, timestamp: fixture.latest.addingTimeInterval(60), kind: .encryptionEnabledByContact
        )
        try await fixture.transcripts.mock.appendNote(note)

        await fixture.select(fixture.first)
        // Armed: the day the note was written on is the one shown.
        #expect(fixture.state.selectedDay == fixture.day(fixture.latest, of: fixture.first))
        #expect(fixture.state.notes == [note])
        #expect(fixture.state.timelineItems.last?.id == note.id)

        await fixture.selectDay(fixture.older, of: fixture.first)
        #expect(fixture.state.notes.isEmpty)
    }

    @Test(arguments: [false, true], [false, true])
    func `new conversation wins regardless of detail completion order`(pauseDay: Bool, oldFinishesFirst: Bool) async throws {
        let fixture = try RaceFixture()
        await fixture.seed()
        let firstGate = await fixture.gates.suspendNext(pauseDay ? .day(fixture.first.id, fixture.latest) : .dates(fixture.first.id))
        let first = Task { await fixture.select(fixture.first) }
        try await firstGate.waitForArrival()
        let secondGate = await fixture.gates.suspendNext(.dates(fixture.second.id))
        let second = Task { await fixture.select(fixture.second) }
        try await secondGate.waitForArrival()
        if oldFinishesFirst {
            await firstGate.open()
            await first.value
            #expect(fixture.state.isLoading)
            #expect(fixture.state.messages.isEmpty)
            await secondGate.open()
        } else {
            await secondGate.open()
            await second.value
            fixture.assertSelected(fixture.second, on: fixture.latest)
            await firstGate.open()
        }
        await first.value
        await second.value
        fixture.assertSelected(fixture.second, on: fixture.latest)
        #expect(!fixture.state.isLoading)
    }

    @Test
    func `explicit date supersedes the automatic latest day`() async throws {
        let fixture = try RaceFixture()
        await fixture.seed()
        let gate = await fixture.gates.suspendNext(.day(fixture.first.id, fixture.latest))
        let automatic = Task { await fixture.select(fixture.first) }
        try await gate.waitForArrival()
        await fixture.selectDay(fixture.older, of: fixture.first)
        await gate.open()
        await automatic.value
        fixture.assertSelected(fixture.first, on: fixture.older)
        #expect(!fixture.state.isLoading)
    }

    @Test(arguments: [false, true])
    func `clearing conversation or date invalidates suspended detail`(clearConversation: Bool) async throws {
        let fixture = try RaceFixture()
        await fixture.seed()
        let gate = await fixture.gates.suspendNext(.day(fixture.first.id, fixture.latest))
        let loading = Task { await fixture.select(fixture.first) }
        try await gate.waitForArrival()
        if clearConversation { await fixture.select(nil) } else { await fixture.selectDay(nil, of: fixture.first) }
        await gate.open()
        await loading.value
        #expect(fixture.state.selectedDay == nil)
        #expect(fixture.state.messages.isEmpty)
        #expect(fixture.state.positions.isEmpty)
        #expect(!fixture.state.isLoading)
        if clearConversation {
            #expect(fixture.state.selection == nil)
            #expect(fixture.state.days.isEmpty)
        }
    }

    @Test(arguments: [false, true])
    func `clearing a date invalidates the pending list of days`(clearDate: Bool) async throws {
        let fixture = try RaceFixture()
        await fixture.seed()
        let gate = await fixture.gates.suspendNext(.dates(fixture.first.id))
        let loading = Task { await fixture.select(fixture.first) }
        defer { loading.cancel(); Task { await gate.open() } }
        try await gate.waitForArrival()
        #expect(fixture.state.selection == .conversation(fixture.first.id))
        #expect(fixture.state.isLoading)
        if clearDate { await fixture.selectDay(nil, of: fixture.first) }
        await gate.open()
        await loading.value
        if clearDate {
            #expect(fixture.state.selectedDay == nil)
            #expect(fixture.state.days.isEmpty)
            #expect(fixture.state.messages.isEmpty)
            #expect(fixture.state.positions.isEmpty)
        } else {
            fixture.assertSelected(fixture.first, on: fixture.latest)
        }
        #expect(!fixture.state.isLoading)
    }

    @Test
    func `local selection during scope refresh wins`() async throws {
        let fixture = try RaceFixture()
        await fixture.seed()
        let gate = await fixture.gates.suspendNext(.conversations)
        let scope = Task { await fixture.state.applyScope(fixture.scope(fixture.first)) }
        try await gate.waitForArrival()
        await fixture.select(fixture.second)
        await gate.open()
        await scope.value
        fixture.assertSelected(fixture.second, on: fixture.latest)
    }

    @Test(arguments: [false, true])
    func `resolved scope supersedes local load but an unmatched scope preserves it`(unmatched: Bool) async throws {
        let fixture = try RaceFixture()
        await fixture.seed()
        let gate = await fixture.gates.suspendNext(.dates(fixture.first.id))
        let local = Task { await fixture.select(fixture.first) }
        try await gate.waitForArrival()
        let target = try unmatched ? Self.conversation(accountID: UUID(), jid: "missing@example.com") : fixture.second
        await fixture.state.applyScope(fixture.scope(target))
        if unmatched { #expect(fixture.state.isLoading) }
        await gate.open()
        await local.value
        fixture.assertSelected(unmatched ? fixture.first : fixture.second, on: fixture.latest)
        #expect(!fixture.state.isLoading)
    }

    @Test(arguments: [false, true])
    func `new scope rejects an older refresh even when the old read fails`(failOldRead: Bool) async throws {
        let fixture = try RaceFixture()
        await fixture.seed()
        let gate = await fixture.gates.suspendNext(.conversations)
        let old = Task { await fixture.state.applyScope(fixture.scope(fixture.first)) }
        try await gate.waitForArrival()
        try await fixture.store.mock.deleteConversation(fixture.first.id)
        await fixture.state.applyScope(fixture.scope(fixture.second, generation: 2))
        await gate.open(failing: failOldRead)
        await old.value
        #expect(fixture.state.allConversations.map(\.id) == [fixture.second.id])
        fixture.assertSelected(fixture.second, on: fixture.latest)
    }

    @Test(arguments: [false, true])
    func `bootstrap cannot overwrite a newer scope list`(pauseAccounts: Bool) async throws {
        let fixture = try RaceFixture()
        await fixture.seed()
        let gate = await fixture.gates.suspendNext(pauseAccounts ? .accounts : .conversations)
        let bootstrap = Task { await fixture.state.load() }
        try await gate.waitForArrival()
        try await fixture.store.mock.deleteConversation(fixture.first.id)
        await fixture.state.applyScope(fixture.scope(fixture.second))
        #expect(fixture.state.isLoading)
        await gate.open()
        await bootstrap.value
        #expect(fixture.state.allConversations.map(\.id) == [fixture.second.id])
        fixture.assertSelected(fixture.second, on: fixture.latest)
        #expect(!fixture.state.isLoading)
    }

    @Test
    func `new bootstrap rejects an older successful conversation list`() async throws {
        let fixture = try RaceFixture()
        await fixture.seed()
        let gate = await fixture.gates.suspendNext(.conversations)
        let old = Task { await fixture.state.load() }
        try await gate.waitForArrival()
        try await fixture.store.mock.deleteConversation(fixture.first.id)
        await fixture.state.load()
        #expect(fixture.state.allConversations.map(\.id) == [fixture.second.id])
        await gate.open()
        await old.value
        #expect(fixture.state.allConversations.map(\.id) == [fixture.second.id])
        #expect(!fixture.state.isLoading)
    }

    @Test(arguments: [false, true], [false, true])
    func `failed scope refresh preserves a successful bootstrap list`(pauseAccounts: Bool, bootstrapFinishesFirst: Bool) async throws {
        let fixture = try RaceFixture()
        await fixture.seed()
        let bootstrapGate = await fixture.gates.suspendNext(pauseAccounts ? .accounts : .conversations)
        let bootstrap = Task { await fixture.state.load() }
        try await bootstrapGate.waitForArrival()
        let scopeGate = await fixture.gates.suspendNext(.conversations)
        let scope = Task { await fixture.state.applyScope(fixture.scope(fixture.second)) }
        do {
            try await scopeGate.waitForArrival()
            if bootstrapFinishesFirst {
                await bootstrapGate.open()
                await bootstrap.value
            }
            await scopeGate.open(failing: true)
            await scope.value
            if !bootstrapFinishesFirst { await bootstrapGate.open() }
            await bootstrap.value
        } catch {
            await bootstrapGate.open()
            await scopeGate.open(failing: true)
            await bootstrap.value
            await scope.value
            throw error
        }
        #expect(Set(fixture.state.allConversations.map(\.id)) == [fixture.first.id, fixture.second.id])
        #expect(!fixture.state.isLoading)
    }

    @Test
    func `duplicate cold open scope cannot undo a subsequent local choice`() async throws {
        let fixture = try RaceFixture()
        await fixture.seed()
        let request = fixture.scope(fixture.first)
        await fixture.state.applyScope(request)
        await fixture.select(fixture.second)
        await fixture.state.applyScope(request)
        fixture.assertSelected(fixture.second, on: fixture.latest)
    }

    @Test(arguments: [false, true])
    func `stale detail failure cannot clear the current loading owner`(pauseDay: Bool) async throws {
        let fixture = try RaceFixture()
        await fixture.seed()
        let oldGate = await fixture.gates.suspendNext(pauseDay ? .day(fixture.first.id, fixture.latest) : .dates(fixture.first.id))
        let old = Task { await fixture.select(fixture.first) }
        try await oldGate.waitForArrival()
        let currentGate = await fixture.gates.suspendNext(.dates(fixture.second.id))
        let current = Task { await fixture.select(fixture.second) }
        try await currentGate.waitForArrival()
        await oldGate.open(failing: true)
        await old.value
        #expect(fixture.state.isLoading)
        #expect(fixture.state.selection == .conversation(fixture.second.id))
        await currentGate.open()
        await current.value
        fixture.assertSelected(fixture.second, on: fixture.latest)
        #expect(!fixture.state.isLoading)
    }
}

extension TranscriptViewerStateScopeTests {
    @Test
    func `the account sections follow a change of the account order while the window is open`() async throws {
        let library = try TranscriptLibraryFixture()
        await library.seed()
        await library.state.load()
        let importKey = TranscriptLibraryFixture.importSource
        #expect(library.state.sidebarSections.map(\.collapseKey) == [library.home.id.uuidString, library.work.id.uuidString, importKey])

        try await library.environment.accountService.moveAccount(library.work.id, to: 0)

        #expect(library.state.sidebarSections.map(\.collapseKey) == [library.work.id.uuidString, library.home.id.uuidString, importKey])
    }

    @Test
    func `an account removed while the window is open keeps its section until the window loads again`() async throws {
        let library = try TranscriptLibraryFixture()
        await library.seed()
        await library.state.load()

        try await library.store.mock.deleteAccount(library.work.id)
        try await library.environment.accountService.loadAccounts()

        #expect(library.state.sidebarSections.map(\.collapseKey).contains(library.work.id.uuidString))
    }

    @Test
    func `an account added while the window is open gets a section once its conversation is listed`() async throws {
        let library = try TranscriptLibraryFixture()
        await library.seed()
        await library.state.load()
        let conversation = try await Self.addAccountWithConversation(to: library)

        await library.state.applyScope(library.scope(conversation))

        #expect(library.state.sidebarSections.map(\.collapseKey).contains(conversation.accountID?.uuidString))
    }

    @Test
    func `a contact of an account added while the window is open goes by their name`() async throws {
        let library = try TranscriptLibraryFixture()
        await library.seed()
        await library.state.load()
        let conversation = try await Self.addAccountWithConversation(to: library)
        try await Self.publish(Self.contact(of: conversation, name: "Erin"), in: library)

        await library.state.applyScope(library.scope(conversation))

        #expect(library.state.title(for: conversation) == "Erin")
    }

    /// Adds a third account that holds one conversation, as the user adding one does.
    private static func addAccountWithConversation(to library: TranscriptLibraryFixture) async throws -> Conversation {
        let added = try Account(id: UUID(), jid: #require(BareJID.parse("new@example.com")), isEnabled: true, connectOnLaunch: false, createdAt: Date())
        let conversation = try TranscriptLibraryFixture.conversation("erin@example.com", accountID: added.id)
        await library.store.mock.addAccount(added)
        await library.store.mock.addConversation(conversation)
        try await library.environment.accountService.loadAccounts()
        return conversation
    }

    private static func contact(of conversation: Conversation, name: String) throws -> Contact {
        try Contact(
            id: UUID(), accountID: #require(conversation.accountID), jid: conversation.jid, name: name, subscription: .both,
            groups: [], isBlocked: false, createdAt: Date()
        )
    }

    /// Stores `contact` and has the roster service publish it, as a roster change does.
    private static func publish(_ contact: Contact, in library: TranscriptLibraryFixture) async throws {
        try await library.store.mock.upsertContact(contact)
        try await library.environment.rosterService.loadContacts(for: contact.accountID)
    }

    /// A window over alice's history whose own copy of her name is out of date: she was renamed after it loaded.
    private static func makeLibraryWithRenamedContact() async throws -> (library: TranscriptLibraryFixture, contact: Contact) {
        let library = try TranscriptLibraryFixture()
        await library.seed()
        var contact = try contact(of: library.alice, name: "Alice Liddell")
        try await publish(contact, in: library)
        await library.state.load()
        try #require(library.state.title(for: library.alice) == "Alice Liddell")
        contact.name = "Alice Hargreaves"
        try await publish(contact, in: library)
        return (library, contact)
    }

    @Test
    func `the open window follows a contact's rename`() async throws {
        let (library, _) = try await Self.makeLibraryWithRenamedContact()

        #expect(library.state.title(for: library.alice) == "Alice Hargreaves")
        library.state.sidebarFilter = "Hargreaves"
        #expect(library.state.sidebarSections.map { $0.conversations.map(\.id) } == [[library.alice.id]])
    }

    @Test
    func `a contact removed while the window is open loses their name there`() async throws {
        let (library, contact) = try await Self.makeLibraryWithRenamedContact()

        try await library.store.mock.deleteContact(contact.id)
        try await library.environment.rosterService.loadContacts(for: contact.accountID)

        #expect(library.state.title(for: library.alice) == "alice@example.com")
        #expect(library.state.contactName(for: library.alice) == nil)
    }

    @Test
    func `a contact keeps their latest name when their account leaves the contact list`() async throws {
        let (library, contact) = try await Self.makeLibraryWithRenamedContact()

        library.environment.rosterService.removeFromContactList(contact.accountID)

        #expect(library.state.title(for: library.alice) == "Alice Hargreaves")
    }

    @Test
    func `selecting an account lists the days of all its conversations newest first, whatever the filter hides`() async throws {
        let library = try TranscriptLibraryFixture()
        await library.seed()
        await library.state.load()
        library.state.sidebarFilter = "alice"
        #expect(library.state.sidebarSections.map { $0.conversations.map(\.id) } == [[library.alice.id]])

        await library.state.select(.account(library.home.id))?.value

        #expect(library.state.days == library.homeDays)
        #expect(library.state.selectedDay == library.day(4, of: library.bob))
        #expect(library.state.shownConversation?.id == library.bob.id)
        #expect(library.state.messages.map(\.body) == ["delta"])
    }

    @Test(arguments: ["zoe", "ZOE", "zoë"])
    func `the filter finds a conversation by its name, ignoring case and diacritics`(filter: String) async throws {
        let library = try TranscriptLibraryFixture()
        await library.seed()
        let zoe = try Conversation(
            id: UUID(), accountID: library.work.id, jid: #require(BareJID.parse("z@example.com")), type: .chat,
            displayName: "Zoë", isMuted: false, unreadCount: 0, createdAt: Date()
        )
        await library.store.mock.addConversation(zoe)
        await library.state.load()

        library.state.sidebarFilter = filter

        #expect(library.state.sidebarSections.map { $0.conversations.map(\.id) } == [[zoe.id]])
    }

    /// The list is built anew whenever an edit of the filter changes whether it has the selected row, and at no other
    /// time: not while the row stays hidden or listed, and not when a click selects another row.
    @Test
    func `the left list is built anew when a filter edit hides the selected row or brings it back`() async throws {
        let library = try TranscriptLibraryFixture()
        await library.seed()
        await library.state.load()
        library.state.sidebarFilter = "alice"
        library.state.sidebarFilter = ""
        #expect(library.state.sidebarListGeneration == 0)

        await library.state.select(.conversation(library.bob.id))?.value
        library.state.sidebarFilter = "alice"
        #expect(library.state.sidebarListGeneration == 1)
        library.state.sidebarFilter = "alic"
        #expect(library.state.sidebarListGeneration == 1)
        library.state.sidebarFilter = "bob"
        #expect(library.state.sidebarListGeneration == 2)

        library.state.sidebarFilter = "alice"
        #expect(library.state.sidebarListGeneration == 3)
        await library.state.select(.conversation(library.alice.id))?.value
        library.state.sidebarFilter = ""
        #expect(library.state.sidebarListGeneration == 3)

        // An account goes with the last of its rows.
        await library.state.select(.account(library.home.id))?.value
        library.state.sidebarFilter = "bob"
        #expect(library.state.sidebarListGeneration == 3)
        library.state.sidebarFilter = "carol"
        #expect(library.state.sidebarListGeneration == 4)
        #expect(library.state.selection == .account(library.home.id))
    }

    @Test
    func `selecting an imported history lists its days, and a find within it marks them`() async throws {
        let library = try TranscriptLibraryFixture()
        await library.seed()
        await library.state.load()

        await library.state.select(.importSource(TranscriptLibraryFixture.importSource))?.value
        let days = [library.day(1, of: library.dave), library.day(0, of: library.dave)]
        #expect(library.state.days == days)

        library.state.toggleFind()
        library.state.setFindText("alpha")
        try await library.settle()

        #expect(try library.state.dayMatches == [TranscriptDayMatches(day: days[1], messageIDs: [library.id("alpha dave")])])
        #expect(library.state.matchCounts == [days[1]: 1])
        // A find marks the days it found matches on. It neither narrows the list nor opens a day.
        #expect(library.state.listedDays == days)
        #expect(library.state.selectedDay == days[0])
    }

    @Test
    func `selecting nothing clears the detail`() async throws {
        let library = try TranscriptLibraryFixture()
        await library.seed()
        await library.state.start(with: nil)
        try #require(!library.state.messages.isEmpty)

        library.state.select(nil)

        #expect(library.state.selection == nil)
        #expect(library.state.days.isEmpty)
        #expect(library.state.selectedDay == nil)
        #expect(library.state.messages.isEmpty)
        #expect(!library.state.isLoading)
    }

    @Test
    func `selecting a conversation whose day is open under its account keeps that day open`() async throws {
        let library = try TranscriptLibraryFixture()
        await library.seed()
        await library.state.start(with: nil)
        let open = library.day(1, of: library.alice)
        await library.state.selectDay(open)?.value

        await library.state.select(.conversation(library.alice.id))?.value

        #expect(library.state.days == [library.day(3, of: library.alice), open])
        #expect(library.state.selectedDay == open)
        #expect(library.state.messages.map(\.body) == ["alpha one", "beta", "alpha two"])
    }

    /// The contact list only holds the contacts of enabled accounts whose roster it loaded, so the window reads the
    /// store.
    @Test
    func `a contact's stored photo is found without its account's roster loaded, and an imported conversation has none`() async throws {
        let library = try TranscriptLibraryFixture()
        await library.seed()
        let photo = Data([1, 2, 3])
        try await library.store.mock.upsertContact(Contact(
            id: UUID(), accountID: library.home.id, jid: library.alice.jid, subscription: .both, groups: [],
            avatarData: photo, isBlocked: false, createdAt: Date()
        ))

        await library.state.load()

        #expect(library.state.avatarData(for: library.alice) == photo)
        #expect(library.state.avatarData(for: library.bob) == nil)
        #expect(library.state.avatarData(for: library.dave) == nil)
    }

    @Test
    func `a conversation goes by its stored contact's name, and the filter finds it by that name`() async throws {
        let library = try TranscriptLibraryFixture()
        await library.seed()
        try await library.store.mock.upsertContact(Contact(
            id: UUID(), accountID: library.home.id, jid: library.alice.jid, name: "Alice Liddell", subscription: .both, groups: [],
            isBlocked: false, createdAt: Date()
        ))

        await library.state.load()
        library.state.sidebarFilter = "Liddell"

        #expect(library.state.title(for: library.alice) == "Alice Liddell")
        #expect(library.state.contactName(for: library.alice) == "Alice Liddell")
        #expect(library.state.title(for: library.bob) == "bob@example.com")
        #expect(library.state.contactName(for: library.bob) == nil)
        #expect(library.state.sidebarSections.map { $0.conversations.map(\.id) } == [[library.alice.id]])
        var stored = library.alice
        stored.displayName = "Stored"
        #expect(library.state.title(for: stored) == "Alice Liddell")
        // A private chat within a room has the room's address and no contact, whatever the roster holds for it.
        var privateChat = library.alice
        privateChat.occupantNickname = "nick"
        privateChat.displayName = "nick"
        #expect(library.state.title(for: privateChat) == "nick")
        #expect(library.state.contactName(for: privateChat) == nil)
    }

    @Test
    func `starting with no request selects the first account and loads its newest day`() async throws {
        let library = try TranscriptLibraryFixture()
        await library.seed()

        await library.state.start(with: nil)

        #expect(library.state.selection == .account(library.home.id))
        #expect(library.state.selectedDay == library.day(4, of: library.bob))
        #expect(library.state.messages.map(\.body) == ["delta"])
    }

    @Test
    func `starting with a request ends on its conversation and lists no other on the way`() async throws {
        let library = try TranscriptLibraryFixture()
        await library.seed()

        await library.state.start(with: library.scope(library.carol))

        #expect(library.state.selection == .conversation(library.carol.id))
        #expect(library.state.selectedDay == library.day(2, of: library.carol))
        #expect(await library.listedConversations == [library.carol.id])
    }

    @Test
    func `a request applied while the start is held in its load wins, and the first account is never selected`() async throws {
        let library = try TranscriptLibraryFixture()
        await library.seed()
        let gate = await library.gates.suspendNext(.conversations)
        let start = Task { await library.state.start(with: nil) }
        try await gate.waitForArrival()

        await library.state.applyScope(library.scope(library.carol))
        await gate.open()
        await start.value

        #expect(library.state.selection == .conversation(library.carol.id))
        #expect(library.state.selectedDay == library.day(2, of: library.carol))
        #expect(await library.listedConversations == [library.carol.id])
    }

    @Test
    func `starting with a request that matches nothing selects nothing`() async throws {
        let library = try TranscriptLibraryFixture()
        await library.seed()
        let ghost = try Self.conversation(accountID: UUID(), jid: "ghost@example.com")

        await library.state.start(with: library.scope(ghost))

        #expect(library.state.selection == nil)
        #expect(library.state.selectedDay == nil)
        #expect(await library.listedConversations.isEmpty)
    }
}

// MARK: - Reading the open day again

extension TranscriptViewerStateScopeTests {
    /// A window on alice's conversation, whose newer day is open.
    private static func openedOnAlice() async throws -> TranscriptLibraryFixture {
        let library = try TranscriptLibraryFixture()
        await library.seed()
        await library.state.load()
        await library.state.select(.conversation(library.alice.id))?.value
        try #require(library.state.selectedDay == library.day(3, of: library.alice))
        return library
    }

    private static func retract(_ body: String, in library: TranscriptLibraryFixture) async throws {
        try await library.transcripts.appendAmendment(
            TranscriptAmendment(action: .retract, targetMessageID: library.id(body)), conversationID: library.alice.id
        )
    }

    @Test
    func `a day read again while another one is opened never shows under that one`() async throws {
        let library = try await Self.openedOnAlice()
        let (newer, older) = (library.day(3, of: library.alice), library.day(1, of: library.alice))
        let refreshGate = await library.gates.suspendNext(.day(library.alice.id, newer.date))
        let refresh = Task { await library.state.refreshDay() }
        try await refreshGate.waitForArrival()
        let openingGate = await library.gates.suspendNext(.day(library.alice.id, older.date))
        let opening = library.state.selectDay(older)
        try await openingGate.waitForArrival()

        await refreshGate.open()
        await refresh.value
        #expect(library.state.selectedDay == older)
        #expect(library.state.messages.isEmpty)

        await openingGate.open()
        await opening?.value
        #expect(library.state.messages.map(\.body) == ["alpha one", "beta", "alpha two"])
    }

    @Test
    func `a day's first load that a refresh overtakes keeps the newer messages, starts at the first and reveals the match`() async throws {
        let library = try await Self.openedOnAlice()
        library.state.toggleFind()
        library.state.setFindText("alpha")
        try await library.settle()
        library.state.findNext()
        try #require(try library.state.currentMatchID == library.id("alpha three"))
        let list = StandInTranscriptList(attachedTo: library.state.scroller)
        let gate = await library.gates.suspendNext(.day(library.alice.id, library.day(1, of: library.alice).date))
        let opening = library.state.findNext()
        try await gate.waitForArrival()
        let isRetracted = { library.state.messages.map(\.isRetracted) }

        try await Self.retract("beta", in: library)
        await library.state.refreshDay()
        #expect(isRetracted() == [false, true, false])
        #expect(list.settledPositions == [.oldest])
        #expect(list.takenRequests.isEmpty)

        await gate.open()
        await opening?.value
        #expect(isRetracted() == [false, true, false])
        #expect(list.settledPositions == [.oldest, .oldest])
        #expect(try list.takenRequests == [.revealWhenShown(library.id("alpha one"))])
    }

    @Test
    func `refreshes asked for while one is reading lead to one more, which brings in what they were asked for`() async throws {
        let library = try await Self.openedOnAlice()
        let read = TranscriptRead.day(library.alice.id, library.day(3, of: library.alice).date)
        let gate = await library.gates.suspendNext(read)
        let refresh = Task { await library.state.refreshDay() }
        try await gate.waitForArrival()
        let readsBefore = await library.gates.seen.count { $0 == read }

        try await Self.retract("alpha three", in: library)
        for _ in 0 ..< 3 {
            await library.state.refreshDay()
        }
        await gate.open()
        await refresh.value

        #expect(await library.gates.seen.count { $0 == read } == readsBefore + 1)
        #expect(library.state.messages.map(\.isRetracted) == [true])
    }
}
