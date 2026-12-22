import DuckoTestSupport
import DuckoXMPP
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoUI

@MainActor
struct ContactInfoWindowStateTests {
    private static let accountID = UUID()

    /// Seeds one contact into the roster and returns a state loaded against it.
    private static func loadedState(
        jid: String = "bob@example.com",
        name: String? = nil,
        localAlias: String? = nil,
        subscription: Contact.Subscription,
        ask: String? = nil,
        conversations: [Conversation] = []
    ) async throws -> ContactInfoWindowState {
        let store = MockPersistenceStore()
        let account = try Account(id: accountID, jid: #require(BareJID.parse("alice@example.com")), isEnabled: true, connectOnLaunch: false, createdAt: Date())
        await store.addAccount(account)
        let contact = try Contact(
            id: UUID(),
            accountID: accountID,
            jid: #require(BareJID.parse(jid)),
            name: name,
            localAlias: localAlias,
            subscription: subscription,
            ask: ask,
            groups: [],
            isBlocked: false,
            createdAt: Date()
        )
        try await store.upsertContact(contact)
        for conversation in conversations {
            try await store.upsertConversation(conversation)
        }
        let environment = AppEnvironment(
            store: store,
            transcripts: MockTranscriptStore(),
            credentialStore: NullCredentialStore()
        )
        try await environment.accountService.loadAccounts()
        try await environment.rosterService.loadContacts(for: accountID)
        try await environment.chatService.loadConversations(for: accountID)

        let state = ContactInfoWindowState(
            ref: ContactInfoRef(accountID: accountID, jid: jid),
            environment: environment
        )
        await state.load()
        return state
    }

    @Test func `presenceDisplay is unknown for a contact whose presence we don't receive`() async throws {
        // subscription `from` means the peer sees us but we get no presence from them,
        // so the display is "presence unknown" rather than offline.
        let state = try await Self.loadedState(subscription: .from)
        #expect(state.presenceDisplay == .unknown)
    }

    @Test func `presenceDisplay is pending while a subscription request is outstanding`() async throws {
        let state = try await Self.loadedState(subscription: .none, ask: "subscribe")
        #expect(state.presenceDisplay == .pending)
    }

    @Test func `load surfaces a profile-fetch error when no client is connected`() async throws {
        let state = try await Self.loadedState(subscription: .both)
        #expect(state.profileError != nil)
    }

    @Test(arguments: [true, false])
    func `the notifications row says whether the contact's chat is muted`(isMuted: Bool) async throws {
        let conversation = try Conversation(
            id: UUID(), accountID: Self.accountID, jid: #require(BareJID.parse("bob@example.com")), type: .chat, pinPosition: nil,
            isMuted: isMuted, unreadCount: 0, createdAt: Date()
        )

        let state = try await Self.loadedState(subscription: .both, conversations: [conversation])

        #expect(state.notificationsLabel == (isMuted ? "Muted" : "On"))
    }

    @Test func `an edit request for the window's contact starts editing and is taken`() async throws {
        let state = try await Self.loadedState(subscription: .both)
        let contactList = ContactListWindowState()
        contactList.pendingEdit = state.ref

        state.takeEditRequest(from: contactList)

        #expect(state.isEditing)
        #expect(contactList.pendingEdit == nil)
    }

    @Test func `an edit request for another contact is left for its window`() async throws {
        let state = try await Self.loadedState(subscription: .both)
        let contactList = ContactListWindowState()
        let otherRef = ContactInfoRef(accountID: Self.accountID, jid: "carol@example.com")
        contactList.pendingEdit = otherRef

        state.takeEditRequest(from: contactList)

        #expect(!state.isEditing)
        #expect(contactList.pendingEdit == otherRef)
    }

    @Test func `editing starts from the private alias rather than the roster name`() async throws {
        let state = try await Self.loadedState(name: "Bob", localAlias: "Bobby", subscription: .both)

        state.beginEditing()

        #expect(state.draftName == "Bobby")
    }

    @Test func `the Name row is on one line while editing starts from the name as stored`() async throws {
        let state = try await Self.loadedState(name: "Bob\u{2028}Builder", subscription: .both)

        #expect(state.nameValue == "Bob Builder")

        state.beginEditing()

        #expect(state.draftName == "Bob\u{2028}Builder")
    }

    @Test func `an action that fails says so in the notice with the account and the contact`() async throws {
        // No account is connected, so Share My Status fails before it reaches a server.
        let state = try await Self.loadedState(subscription: .none)

        await state.shareStatus()

        let error = RosterService.RosterServiceError.notConnected(Self.accountID)
        #expect(state.rosterNotice == "alice@example.com: bob@example.com: \(error.localizedDescription)")
    }
}

// MARK: - Live state

extension ContactInfoWindowStateTests {
    @Test func `the open window shows a pre-approval the roster confirms after Share My Status`() async throws {
        let fixture = try await ContactInfoFixture.connected(item: "<item jid='bob@example.com' name='Bob' subscription='to'/>", preApproval: true)
        let state = fixture.state()
        await state.refreshPreApprovalSupport()
        #expect(state.statusSharing?.offersShareStatus == true)

        await state.shareStatus()
        _ = try await fixture.server.next("type=\"subscribed\"")
        await fixture.server.transport.simulateReceive(
            "<iq type='set' id='approved'><query xmlns='jabber:iq:roster'><item jid='bob@example.com' name='Bob' subscription='to' approved='true'/></query></iq>"
        )
        try await eventually { fixture.environment.rosterService.contact(jidString: "bob@example.com", accountID: fixture.accountID)?.isPreApproved == true }

        #expect(state.statusSharing?.lines.last == "Bob can see your status as soon as Bob asks.")
        #expect(state.statusSharing?.offersShareStatus == false)
        #expect(state.rosterNotice == nil)
        await fixture.tearDown()
    }

    @Test func `the open window offers Share My Status for a request that arrives after it opened`() async throws {
        let fixture = try await ContactInfoFixture.connected(item: "<item jid='bob@example.com' name='Bob' subscription='none'/>", preApproval: false)
        let state = fixture.state()
        await state.refreshPreApprovalSupport()
        #expect(state.statusSharing?.offersShareStatus == false)

        try await fixture.environment.presenceService.handleEvent(.presenceSubscriptionRequest(from: #require(BareJID.parse("bob@example.com"))), accountID: fixture.accountID)

        #expect(state.statusSharing?.offersShareStatus == true)
        #expect(state.statusSharing?.lines.contains("If Bob asks to see it, you can accept.") == false)
        await fixture.tearDown()
    }

    @Test func `a reconnect to a server without pre-approval takes Share My Status away`() async throws {
        let item = "<item jid='bob@example.com' name='Bob' subscription='to'/>"
        let fixture = try await ContactInfoFixture.connected(item: item, preApproval: true)
        let state = fixture.state()
        await state.refreshPreApprovalSupport()
        #expect(state.statusSharing?.offersShareStatus == true)

        await fixture.environment.accountService.disconnect(accountID: fixture.accountID)
        #expect(state.supportsPreApproval == nil)
        #expect(state.statusSharing?.offersShareStatus != true)
        await state.refreshPreApprovalSupport()

        try await fixture.connect(item: item, preApproval: false)
        await state.refreshPreApprovalSupport()
        #expect(state.supportsPreApproval == false)
        #expect(state.statusSharing?.offersShareStatus == false)
        #expect(state.statusSharing?.lines.last == "If Bob asks to see it, you can accept.")
        await fixture.tearDown()
    }

    @Test func `a save for a contact removed and added again since editing began sends nothing`() async throws {
        let item = "<item jid='bob@example.com' name='Bob' subscription='both'/>"
        let fixture = try await ContactInfoFixture.connected(item: item, preApproval: false)
        let state = fixture.state()
        let original = try #require(state.contact)
        state.beginEditing()
        state.draftName = "Robert"
        await fixture.server.transport.simulateReceive("<iq type='set' id='removed'><query xmlns='jabber:iq:roster'><item jid='bob@example.com' subscription='remove'/></query></iq>")
        try await eventually { state.contact == nil }
        await fixture.server.transport.simulateReceive("<iq type='set' id='readded'><query xmlns='jabber:iq:roster'>\(item)</query></iq>")
        try await eventually { state.contact.map { $0.id != original.id } == true }

        let refusal = RosterCommandError(
            operation: .update, accountID: fixture.accountID, jid: "bob@example.com", status: .notSent,
            detail: "The contact was removed or replaced in the meantime. Start the change again"
        )
        // The replacement is never taken as the contact the edit is for, so a second Done is refused too.
        for _ in 1 ... 2 {
            await state.saveEdits()

            #expect(state.isEditing)
            #expect(state.draftName == "Robert")
            #expect(state.rosterNotice == "alice@example.com: bob@example.com: \(refusal.localizedDescription)")
            state.rosterNotice = nil
        }
        let rosterSets = await fixture.rosterSets()
        #expect(rosterSets.isEmpty)
        await fixture.tearDown()
    }

    @Test func `the edit holds still while its save awaits the server and ends once the roster matches`() async throws {
        let fixture = try await ContactInfoFixture.connected(item: "<item jid='bob@example.com' name='Bob' subscription='both'/>", preApproval: false)
        let state = fixture.state()
        state.beginEditing()
        state.draftName = "Robert"

        let save = Task { await state.saveEdits() }
        let set = try await fixture.server.next("type=\"set\"")
        state.cancelEditing()
        state.beginEditing()
        #expect(state.isEditing)
        #expect(state.draftName == "Robert")

        await fixture.server.reply(to: set)
        let readback = try await fixture.server.next("type=\"get\"")
        await fixture.server.reply(to: readback, contents: "<query xmlns='jabber:iq:roster'><item jid='bob@example.com' name='Robert' subscription='both'/></query>")
        await save.value

        #expect(!state.isEditing)
        #expect(state.rosterNotice == nil)
        await fixture.tearDown()
    }

    @Test func `a save the roster only partly confirms stays in edit mode and says why`() async throws {
        let fixture = try await ContactInfoFixture.connected(item: "<item jid='bob@example.com' name='Bob' subscription='both'/>", preApproval: false)
        let state = fixture.state()
        state.beginEditing()
        state.draftName = "Robert"

        let save = Task { await state.saveEdits() }
        try await fixture.server.reply(to: fixture.server.next("type=\"set\""))
        let readback = try await fixture.server.next("type=\"get\"")
        await fixture.server.reply(to: readback, contents: "<query xmlns='jabber:iq:roster'><item jid='bob@example.com' name='Rob' subscription='both'/></query>")
        await save.value

        #expect(state.isEditing)
        #expect(state.rosterNotice?.hasPrefix("alice@example.com: ") == true)
        await fixture.tearDown()
    }

    @Test func `a save refused for a name changed elsewhere goes out on the next Done`() async throws {
        let fixture = try await ContactInfoFixture.connected(item: "<item jid='bob@example.com' name='Bob' subscription='both'/>", preApproval: false)
        let state = fixture.state()
        state.beginEditing()
        state.draftName = "Robert"
        await fixture.server.transport.simulateReceive(
            "<iq type='set' id='renamed'><query xmlns='jabber:iq:roster'><item jid='bob@example.com' name='Rob' subscription='both'/></query></iq>"
        )
        try await eventually { state.contact?.name == "Rob" }

        await state.saveEdits()

        #expect(state.isEditing)
        #expect(state.draftName == "Robert")
        let refusal = RosterCommandError(
            operation: .update, accountID: fixture.accountID, jid: "bob@example.com", status: .notSent,
            detail: "The contact changed in the meantime. Check it and try again"
        )
        #expect(state.rosterNotice == "alice@example.com: bob@example.com: \(refusal.localizedDescription)")
        #expect(await fixture.rosterSets().isEmpty)

        let save = Task { await state.saveEdits() }
        let set = try await fixture.server.next("type=\"set\"")
        await fixture.server.reply(to: set)
        let readback = try await fixture.server.next("type=\"get\"")
        await fixture.server.reply(to: readback, contents: "<query xmlns='jabber:iq:roster'><item jid='bob@example.com' name='Robert' subscription='both'/></query>")
        await save.value

        #expect(set.contains("name=\"Robert\""))
        #expect(!state.isEditing)
        #expect(state.rosterNotice == nil)
        await fixture.tearDown()
    }

    @Test func `a save the read-back contradicts goes out again on the next Done`() async throws {
        let fixture = try await ContactInfoFixture.connected(item: "<item jid='bob@example.com' name='Bob' subscription='both'/>", preApproval: false)
        let state = fixture.state()
        state.beginEditing()
        state.draftName = "Robert"

        let firstSave = Task { await state.saveEdits() }
        try await fixture.server.reply(to: fixture.server.next("type=\"set\""))
        let firstReadback = try await fixture.server.next("type=\"get\"")
        await fixture.server.reply(to: firstReadback, contents: "<query xmlns='jabber:iq:roster'><item jid='bob@example.com' name='Rob' subscription='both'/></query>")
        await firstSave.value
        #expect(state.isEditing)
        // The read-back changed the contact's name, which a retry for the contact as editing began would refuse.
        try await eventually { state.contact?.name == "Rob" }

        let retry = Task { await state.saveEdits() }
        let set = try await fixture.server.next("type=\"set\"")
        await fixture.server.reply(to: set)
        let readback = try await fixture.server.next("type=\"get\"")
        await fixture.server.reply(to: readback, contents: "<query xmlns='jabber:iq:roster'><item jid='bob@example.com' name='Robert' subscription='both'/></query>")
        await retry.value

        #expect(set.contains("name=\"Robert\""))
        #expect(!state.isEditing)
        #expect(state.rosterNotice == nil)
        await fixture.tearDown()
    }

    @Test func `a retry after a refusal keeps another device's change to a field the user left as it was`() async throws {
        let fixture = try await ContactInfoFixture.connected(
            item: "<item jid='bob@example.com' name='Bob' subscription='both'><group>Friends</group></item>", preApproval: false
        )
        let state = fixture.state()
        state.beginEditing()
        state.draftName = "Robert"
        await fixture.server.transport.simulateReceive(
            "<iq type='set' id='moved'><query xmlns='jabber:iq:roster'><item jid='bob@example.com' name='Bob' subscription='both'><group>Family</group></item></query></iq>"
        )
        try await eventually { state.contact?.groups == ["Family"] }

        await state.saveEdits()

        #expect(state.isEditing)
        #expect(state.rosterNotice != nil)
        #expect(state.draftName == "Robert")
        #expect(state.draftGroupChoice == .group("Family"))
        let set = try await retry(state, fixture: fixture, readback: "<item jid='bob@example.com' name='Robert' subscription='both'><group>Family</group></item>")
        #expect(set.contains("name=\"Robert\""))
        #expect(set.contains("<group>Family</group>"))
        #expect(!set.contains("<group>Friends</group>"))
        await fixture.tearDown()
    }

    @Test func `a retry after a refusal keeps the group the user chose and takes the name another device set`() async throws {
        let fixture = try await ContactInfoFixture.connected(
            item: "<item jid='bob@example.com' name='Bob' subscription='both'><group>Friends</group></item>", preApproval: false
        )
        let state = fixture.state()
        state.beginEditing()
        state.draftGroupChoice = .group("Work")
        await fixture.server.transport.simulateReceive(
            "<iq type='set' id='renamed'><query xmlns='jabber:iq:roster'><item jid='bob@example.com' name='Rob' subscription='both'><group>Friends</group></item></query></iq>"
        )
        try await eventually { state.contact?.name == "Rob" }

        await state.saveEdits()

        #expect(state.isEditing)
        #expect(state.draftName == "Rob")
        #expect(state.draftGroupChoice == .group("Work"))
        let set = try await retry(state, fixture: fixture, readback: "<item jid='bob@example.com' name='Rob' subscription='both'><group>Work</group></item>")
        #expect(set.contains("name=\"Rob\""))
        #expect(set.contains("<group>Work</group>"))
        await fixture.tearDown()
    }

    @Test func `a retry after a refusal saves several groups left as they were as the roster now holds them`() async throws {
        let fixture = try await ContactInfoFixture.connected(
            item: "<item jid='bob@example.com' name='Bob' subscription='both'><group>Friends</group><group>Family</group></item>", preApproval: false
        )
        let state = fixture.state()
        state.beginEditing()
        #expect(state.draftGroupChoice == .multiple)
        state.draftName = "Robert"
        await fixture.server.transport.simulateReceive(
            "<iq type='set' id='moved'><query xmlns='jabber:iq:roster'><item jid='bob@example.com' name='Bob' subscription='both'><group>Friends</group></item></query></iq>"
        )
        try await eventually { state.contact?.groups == ["Friends"] }

        await state.saveEdits()

        #expect(state.isEditing)
        #expect(state.draftGroupChoice == .group("Friends"))
        let set = try await retry(state, fixture: fixture, readback: "<item jid='bob@example.com' name='Robert' subscription='both'><group>Friends</group></item>")
        #expect(set.contains("<group>Friends</group>"))
        #expect(!set.contains("<group>Family</group>"))
        await fixture.tearDown()
    }

    /// A Name left alone shows the private alias, which no roster change touches: it takes the server name another
    /// device set, and keeps the alias while the server name stays.
    @Test(arguments: [("Robert", "Friends", "Robert"), ("Bob", "Family", "Bobby")])
    func `a retry for a contact with a private alias follows another device's rename of a Name left alone`(
        remoteName: String, remoteGroup: String, expectedName: String
    ) async throws {
        let fixture = try await ContactInfoFixture.connected(
            item: "<item jid='bob@example.com' name='Bob' subscription='both'><group>Friends</group></item>", preApproval: false
        )
        let original = try #require(fixture.state().contact)
        try await fixture.environment.store.updateContactIfExists(original.id, accountID: fixture.accountID, update: .alias("Bobby"))
        try await fixture.environment.rosterService.loadContacts(for: fixture.accountID)
        let state = fixture.state()
        state.beginEditing()
        #expect(state.draftName == "Bobby")
        state.draftGroupChoice = .group("Work")
        await fixture.server.transport.simulateReceive(
            "<iq type='set' id='edited'><query xmlns='jabber:iq:roster'><item jid='bob@example.com' name='\(remoteName)' subscription='both'><group>\(remoteGroup)</group></item></query></iq>"
        )
        try await eventually { state.contact?.name == remoteName && state.contact?.groups == [remoteGroup] }

        await state.saveEdits()

        #expect(state.isEditing)
        #expect(state.rosterNotice != nil)
        #expect(state.draftName == expectedName)
        #expect(state.draftGroupChoice == .group("Work"))
        let set = try await retry(state, fixture: fixture, readback: "<item jid='bob@example.com' name='\(expectedName)' subscription='both'><group>Work</group></item>")
        #expect(set.contains("name=\"\(expectedName)\""))
        #expect(set.contains("<group>Work</group>"))
        await fixture.tearDown()
    }

    /// Another device first saves one field as the user typed it, then changes it again. The typed value must stay,
    /// though after the first refusal it equals the roster's.
    @Test(arguments: [
        [("Rob", "Family"), ("Robert", "Family")],
        [("Robby", "Work"), ("Robby", "Family")]
    ])
    func `values the user typed stay through successive refusals`(remoteEdits: [(String, String)]) async throws {
        let fixture = try await ContactInfoFixture.connected(
            item: "<item jid='bob@example.com' name='Bob' subscription='both'><group>Friends</group></item>", preApproval: false
        )
        let state = fixture.state()
        state.beginEditing()
        state.draftName = "Rob"
        state.draftGroupChoice = .group("Work")
        // Each change of another device matches neither the contact the edit is for nor the draft, so each Done refuses.
        for (index, (name, group)) in remoteEdits.enumerated() {
            await fixture.server.transport.simulateReceive(
                "<iq type='set' id='edit-\(index)'><query xmlns='jabber:iq:roster'><item jid='bob@example.com' name='\(name)' subscription='both'><group>\(group)</group></item></query></iq>"
            )
            try await eventually { state.contact?.name == name && state.contact?.groups == [group] }

            await state.saveEdits()

            #expect(state.isEditing)
            #expect(state.rosterNotice != nil)
            #expect(state.draftName == "Rob")
            #expect(state.draftGroupChoice == .group("Work"))
            state.rosterNotice = nil
        }
        #expect(await fixture.rosterSets().isEmpty)

        let set = try await retry(state, fixture: fixture, readback: "<item jid='bob@example.com' name='Rob' subscription='both'><group>Work</group></item>")
        #expect(set.contains("name=\"Rob\""))
        #expect(set.contains("<group>Work</group>"))
        await fixture.tearDown()
    }

    /// The user changes one field and another device changes the other one twice.
    @Test(arguments: [true, false])
    func `a field left alone follows each change another device makes`(userChangesName: Bool) async throws {
        let fixture = try await ContactInfoFixture.connected(
            item: "<item jid='bob@example.com' name='Bob' subscription='both'><group>Friends</group></item>", preApproval: false
        )
        let state = fixture.state()
        state.beginEditing()
        if userChangesName {
            state.draftName = "Rob"
        } else {
            state.draftGroupChoice = .group("Work")
        }
        let remoteEdits = userChangesName ? [("Bob", "Family"), ("Bob", "Home")] : [("Robert", "Friends"), ("Bobby", "Friends")]
        for (index, (name, group)) in remoteEdits.enumerated() {
            await fixture.server.transport.simulateReceive(
                "<iq type='set' id='edit-\(index)'><query xmlns='jabber:iq:roster'><item jid='bob@example.com' name='\(name)' subscription='both'><group>\(group)</group></item></query></iq>"
            )
            try await eventually { state.contact?.name == name && state.contact?.groups == [group] }

            await state.saveEdits()

            #expect(state.isEditing)
            #expect(state.draftName == (userChangesName ? "Rob" : name))
            #expect(state.draftGroupChoice == (userChangesName ? .group(group) : .group("Work")))
            state.rosterNotice = nil
        }
        #expect(await fixture.rosterSets().isEmpty)
        await fixture.tearDown()
    }

    @Test(arguments: [true, false])
    func `a field the user changed stays theirs after they restore its first value`(name: Bool) async throws {
        let fixture = try await ContactInfoFixture.connected(
            item: "<item jid='bob@example.com' name='Bob' subscription='both'><group>Friends</group></item>", preApproval: false
        )
        let state = fixture.state()
        state.beginEditing()
        if name { state.draftName = "Rob" } else { state.draftGroupChoice = .group("Work") }
        let remoteEdits = name ? [("Robert", "Family"), ("Roberto", "Family")] : [("Bob", "Family"), ("Bob", "Home")]
        for (index, (remoteName, remoteGroup)) in remoteEdits.enumerated() {
            await fixture.server.transport.simulateReceive(
                "<iq type='set' id='edit-\(index)'><query xmlns='jabber:iq:roster'><item jid='bob@example.com' name='\(remoteName)' subscription='both'><group>\(remoteGroup)</group></item></query></iq>"
            )
            try await eventually { state.contact?.name == remoteName && state.contact?.groups == [remoteGroup] }

            await state.saveEdits()

            #expect(state.isEditing)
            state.rosterNotice = nil
            // After the first refusal the user puts back the value the field started with.
            if index == 0 {
                if name { state.draftName = "Bob" } else { state.draftGroupChoice = .group("Friends") }
            }
        }
        if name {
            #expect(state.draftName == "Bob")
        } else {
            #expect(state.draftGroupChoice == .group("Friends"))
        }
        #expect(await fixture.rosterSets().isEmpty)
        await fixture.tearDown()
    }

    @Test func `a save the server confirmed whose alias could not be cleared still follows later changes`() async throws {
        let fixture = try await ContactInfoFixture.connected(
            item: "<item jid='bob@example.com' name='Bob' subscription='both'><group>Friends</group></item>", preApproval: false
        )
        let store = try #require(fixture.environment.store as? MockPersistenceStore)
        let original = try #require(fixture.state().contact)
        try await store.updateContactIfExists(original.id, accountID: fixture.accountID, update: .alias("Bobby"))
        try await fixture.environment.rosterService.loadContacts(for: fixture.accountID)
        let state = fixture.state()
        state.beginEditing()
        state.draftGroupChoice = .group("Work")
        await store.failNextContactUpdates()

        let save = Task { await state.saveEdits() }
        try await fixture.server.reply(to: fixture.server.next("type=\"set\""))
        let readback = try await fixture.server.next("type=\"get\"")
        await fixture.server.reply(to: readback, contents: "<query xmlns='jabber:iq:roster'><item jid='bob@example.com' name='Bobby' subscription='both'><group>Work</group></item></query>")
        await save.value
        #expect(state.isEditing)
        #expect(state.rosterNotice != nil)
        state.rosterNotice = nil

        // Another device names the contact Bob again. The Name the user left alone follows it.
        await fixture.server.transport.simulateReceive(
            "<iq type='set' id='renamed'><query xmlns='jabber:iq:roster'><item jid='bob@example.com' name='Bob' subscription='both'><group>Work</group></item></query></iq>"
        )
        try await eventually { state.contact?.name == "Bob" }
        await state.saveEdits()

        #expect(state.isEditing)
        #expect(state.draftName == "Bob")
        await fixture.tearDown()
    }

    @Test(arguments: [false, true])
    func `an edit whose contact is removed ends and says so`(whileSaving: Bool) async throws {
        let fixture = try await ContactInfoFixture.connected(item: "<item jid='bob@example.com' name='Bob' subscription='both'/>", preApproval: false)
        let state = fixture.state()
        state.beginEditing()
        state.draftName = "Robert"
        let save = whileSaving ? Task { await state.saveEdits() } : nil
        let set = whileSaving ? try await fixture.server.next("type=\"set\"") : nil

        await fixture.server.transport.simulateReceive("<iq type='set' id='removed'><query xmlns='jabber:iq:roster'><item jid='bob@example.com' subscription='remove'/></query></iq>")
        try await eventually { state.contact == nil }
        state.endEditingIfContactRemoved()

        if let save, let set {
            // A save waiting for its answer ends the edit itself once answered.
            #expect(state.isEditing)
            await fixture.server.reply(to: set)
            let readback = try await fixture.server.next("type=\"get\"")
            await fixture.server.reply(to: readback, contents: "<query xmlns='jabber:iq:roster'/>")
            await save.value
        } else {
            #expect(state.rosterNotice?.contains("The contact was removed in the meantime") == true)
        }
        #expect(!state.isEditing)
        #expect(state.rosterNotice != nil)
        await fixture.tearDown()
    }

    @Test func `a retry goes out when the roster already holds what a failed save sent`() async throws {
        let fixture = try await ContactInfoFixture.connected(item: "<item jid='bob@example.com' name='Bob' subscription='both'/>", preApproval: false)
        let state = fixture.state()
        state.beginEditing()
        state.draftName = "Robert"

        let save = Task { await state.saveEdits() }
        let failed = try await fixture.server.next("type=\"set\"")
        let failedID = try #require(extractIQID(from: failed))
        await fixture.server.transport.simulateReceive(
            "<iq type='error' id='\(failedID)'><error type='wait'><internal-server-error xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></error></iq>"
        )
        await save.value
        #expect(state.isEditing)
        #expect(state.rosterNotice != nil)
        // The server applied the change after all, and its push arrives after the save was answered.
        await fixture.server.transport.simulateReceive(
            "<iq type='set' id='applied'><query xmlns='jabber:iq:roster'><item jid='bob@example.com' name='Robert' subscription='both'/></query></iq>"
        )
        try await eventually { state.contact?.name == "Robert" }

        let set = try await retry(state, fixture: fixture, readback: "<item jid='bob@example.com' name='Robert' subscription='both'/>")
        #expect(set.contains("name=\"Robert\""))
        await fixture.tearDown()
    }

    /// Presses Done again, answers its roster set and its read-back with `readback`, and expects the edit to end.
    private func retry(_ state: ContactInfoWindowState, fixture: ContactInfoFixture, readback: String) async throws -> String {
        let save = Task { await state.saveEdits() }
        let set = try await fixture.server.next("type=\"set\"")
        await fixture.server.reply(to: set)
        let get = try await fixture.server.next("type=\"get\"")
        await fixture.server.reply(to: get, contents: "<query xmlns='jabber:iq:roster'>\(readback)</query>")
        await save.value
        #expect(!state.isEditing)
        #expect(state.rosterNotice == nil)
        return set
    }

    @Test func `saving a new group for an unnamed contact sends no name`() async throws {
        let fixture = try await ContactInfoFixture.connected(
            item: "<item jid='bob@example.com' subscription='both'><group>Friends</group></item>", preApproval: false
        )
        let state = fixture.state()
        state.beginEditing()
        #expect(state.draftName.isEmpty)
        state.draftGroupChoice = .newGroup
        state.draftNewGroupName = "Work"

        let save = Task { await state.saveEdits() }
        let set = try await fixture.server.next("type=\"set\"")
        await fixture.server.reply(to: set)
        let readback = try await fixture.server.next("type=\"get\"")
        await fixture.server.reply(to: readback, contents: "<query xmlns='jabber:iq:roster'><item jid='bob@example.com' subscription='both'><group>Work</group></item></query>")
        await save.value

        #expect(!set.contains("name="))
        #expect(set.contains("<group>Work</group>"))
        #expect(!state.isEditing)
        await fixture.tearDown()
    }
}

/// An account connected over a `MockTransport` with one roster item, which can reconnect to a server offering other
/// features.
@MainActor
private final class ContactInfoFixture {
    let environment: AppEnvironment
    let accountID: UUID
    private(set) var server: MockServerSession
    private var transports: [MockTransport]

    private init(environment: AppEnvironment, accountID: UUID, transports: [MockTransport]) {
        self.environment = environment
        self.accountID = accountID
        self.transports = transports
        self.server = MockServerSession(transport: transports[0])
    }

    static func connected(item: String, preApproval: Bool) async throws -> ContactInfoFixture {
        let transports = [MockTransport(), MockTransport()]
        let vendor = TransportVendor(transports)
        let environment = AppEnvironment(
            store: MockPersistenceStore(), transcripts: MockTranscriptStore(), credentialStore: NullCredentialStore(),
            clientFactory: MockXMPPClientFactory(transportForAccount: { _ in vendor.next() }, modulesForAccount: { _ in [RosterModule()] })
        )
        let accountID = try await environment.accountService.createAccount(jidString: "alice@example.com")
        let fixture = ContactInfoFixture(environment: environment, accountID: accountID, transports: transports)
        try await fixture.connect(item: item, preApproval: preApproval)
        return fixture
    }

    /// Connects on the next transport, answering the roster request with `item`.
    func connect(item: String, preApproval: Bool) async throws {
        server = MockServerSession(transport: transports.removeFirst())
        let preApprovalFeature = preApproval ? "<sub xmlns='urn:xmpp:features:pre-approval'/>" : ""
        let features = "<features xmlns='http://etherx.jabber.org/streams'><bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'/>\(preApprovalFeature)</features>"
        try await server.connect(environment, accountID: accountID, postAuthFeatures: features) { server in
            let initial = try await server.next("jabber:iq:roster")
            await server.reply(to: initial, contents: "<query xmlns='jabber:iq:roster'>\(item)</query>")
        }
        try await eventually {
            self.environment.accountService.connectedClient(for: self.accountID) != nil
                && self.environment.rosterService.contact(jidString: "bob@example.com", accountID: self.accountID) != nil
        }
        await server.transport.clearSentBytes()
    }

    func state() -> ContactInfoWindowState {
        ContactInfoWindowState(ref: ContactInfoRef(accountID: accountID, jid: "bob@example.com"), environment: environment)
    }

    func rosterSets() async -> [String] {
        await server.transport.sentBytes.map { String(decoding: $0, as: UTF8.self) }
            .filter { $0.contains("jabber:iq:roster") && $0.contains("type=\"set\"") }
    }

    func tearDown() async {
        await environment.accountService.disconnect(accountID: accountID)
        await environment.shutdown(within: .seconds(2))
    }
}
