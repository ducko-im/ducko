import DuckoTestSupport
import DuckoXMPP
import Foundation
import Synchronization
import Testing
@testable import DuckoCore
@testable import DuckoUI

private let roomJID = "pond@conference.example.com"

@MainActor
struct RoomSettingsWindowStateTests {
    // MARK: - Members

    @Test(arguments: RoleOrderCase.all)
    func `Save alone sends the staged roles, granting before taking any away and the user's own change last`(_ testCase: RoleOrderCase) async throws {
        let fixture = try await RoomSettingsFixture.connected(lists: testCase.lists)
        let state = fixture.state
        await state.load()
        await fixture.transport.clearSentBytes()

        for address in testCase.added {
            state.newAddress = address
            state.addAddress()
        }
        for (jid, role) in testCase.picks {
            state.pick(role, for: jid)
        }
        #expect(await fixture.sentRequests().isEmpty)

        await state.save()

        let requests = await fixture.sentRequests()
        #expect(requests.first.flatMap(RoomRequest.init(stanza:)) == .configSubmit)
        #expect(requests.dropFirst().compactMap(itemJID(in:)) == testCase.expectedOrder)
        #expect(fixture.dismissals == 1)
        #expect(state.staged.isEmpty)
        #expect(state.baseline == testCase.expectedBaseline)
        await fixture.tearDown()
    }

    @Test func `a failed role change shows the roles already sent as their new roles and keeps the rest staged`() async throws {
        let fixture = try await RoomSettingsFixture.connected(lists: [
            "owner": ["alice@example.com"],
            "member": ["bob@example.com", "carol@example.com"]
        ])
        let state = fixture.state
        await state.load()
        state.pick(.set(.admin), for: "bob@example.com")
        state.pick(.set(.outcast), for: "carol@example.com")
        state.newAddress = "dave@example.com"
        state.addAddress()
        fixture.server.refuse(.roleChange("dave@example.com"))

        await state.save()

        #expect(state.baseline == ["alice@example.com": .owner, "bob@example.com": .admin, "carol@example.com": .member])
        #expect(state.staged == ["dave@example.com": .set(.member), "carol@example.com": .set(.outcast)])
        #expect(state.actionError?.contains("dave@example.com") == true)
        #expect(state.completion == nil)
        #expect(fixture.dismissals == 0)
        await fixture.tearDown()
    }

    @Test(arguments: [false, true])
    func `a retried Save resends the configuration only when the form changed after it was sent`(editsForm: Bool) async throws {
        let fixture = try await RoomSettingsFixture.connected(lists: ["owner": ["alice@example.com"], "member": ["bob@example.com"]])
        let state = fixture.state
        await state.load()
        state.pick(.set(.admin), for: "bob@example.com")
        fixture.server.refuse(.roleChange("bob@example.com"))
        await state.save()
        #expect(state.submittedConfig != nil)

        if editsForm {
            state.form.setValues(["Frog Pond"], forVariable: "muc#roomconfig_roomname")
        }
        fixture.server.accept(.roleChange("bob@example.com"))
        await fixture.transport.clearSentBytes()
        await state.save()

        let requests = await fixture.sentRequests()
        #expect(requests.contains { RoomRequest(stanza: $0) == .configSubmit } == editsForm)
        #expect(requests.compactMap(itemJID(in:)) == ["bob@example.com"])
        #expect(fixture.dismissals == 1)
        await fixture.tearDown()
    }

    @Test func `while Save runs the window's controls are disabled and a second Save or Destroy sends nothing`() async throws {
        let fixture = try await RoomSettingsFixture.connected(lists: ["owner": ["alice@example.com"]])
        let state = fixture.state
        await state.load()
        await fixture.transport.blockSends { RoomRequest(stanza: $0) == .configSubmit }

        let saving = Task { await state.save() }
        await fixture.transport.waitForBlockedSend()
        #expect(state.completion == .saving)
        #expect(state.isBusy)
        #expect(!state.canSave)
        await state.save()
        await state.destroy(includeHistory: false)
        await fixture.transport.releaseBlockedSends()
        await saving.value

        let requests = await fixture.sentRequests()
        #expect(requests.map(RoomRequest.init(stanza:)) == [.configSubmit])
        #expect(fixture.dismissals == 1)
        await fixture.tearDown()
    }

    @Test(arguments: [RoomRequest.configSubmit, .destroy])
    func `a Save or Destroy that went through closes the window once it no longer counts as writing, and the close unlocks nothing`(
        action: RoomRequest
    ) async throws {
        let fixture = try await RoomSettingsFixture.connected(lists: ["owner": ["alice@example.com"]])
        try await fixture.markNewlyCreated()
        let state = fixture.state
        await state.load()

        if action == .destroy {
            await state.destroy(includeHistory: false)
        } else {
            await state.save()
        }
        state.windowClosed = true
        await state.finishWithoutSaving()

        #expect(fixture.writingAtDismissal == [false])
        #expect(await fixture.sentRequests().map(RoomRequest.init(stanza:)) == [action])
        await fixture.tearDown()
    }

    @Test func `Add canonicalizes the address and lists it once, and Remove on an added address unstages it`() async throws {
        let fixture = try await RoomSettingsFixture.connected(lists: ["owner": ["alice@example.com"], "member": ["bob@example.com"]])
        let state = fixture.state
        await state.load()

        state.newAddress = " Bob@Example.COM "
        state.addAddress()
        #expect(state.staged.isEmpty)
        #expect(state.selectedMemberJID == "bob@example.com")

        for typed in [" Carol@Example.COM ", "carol@example.com"] {
            state.newAddress = typed
            state.addAddress()
        }
        #expect(state.staged == ["carol@example.com": .set(.member)])
        #expect(state.memberRows.map(\.jid) == ["alice@example.com", "bob@example.com", "carol@example.com"])

        state.pick(.remove, for: "carol@example.com")
        #expect(state.staged.isEmpty)
        #expect(state.memberRows.map(\.jid) == ["alice@example.com", "bob@example.com"])
        await fixture.tearDown()
    }

    /// The private chat shares the room's address, and another account has the room under another name. Both list first,
    /// since their last messages are newer.
    @Test func `the window names the room, not an occupant the user chats with privately`() async throws {
        let fixture = try await RoomSettingsFixture.connected(lists: [:])
        #expect(fixture.state.roomName == "pond")
        let room = try #require(BareJID.parse(roomJID))
        let otherAccountID = try await fixture.environment.accountService.createAccount(jidString: "alice@example.org")
        for (index, (accountID, name, nickname)) in [
            (fixture.accountID, "Pond Club", String?.none), (fixture.accountID, "marco", "marco"), (otherAccountID, "Pond", nil)
        ].enumerated() {
            let date = Date(timeIntervalSince1970: Double(index))
            await fixture.store.addConversation(Conversation(
                id: UUID(), accountID: accountID, jid: room, type: nickname == nil ? .groupchat : .chat, displayName: name,
                isMuted: false, lastMessageDate: date, unreadCount: 0, occupantNickname: nickname, createdAt: date
            ))
        }
        for accountID in [fixture.accountID, otherAccountID] {
            try await fixture.environment.chatService.loadConversations(for: accountID)
        }
        try #require(fixture.environment.chatService.openConversations.map(\.displayTitle) == ["Pond", "marco", "Pond Club"])

        #expect(fixture.state.roomName == "Pond Club")
        await fixture.tearDown()
    }

    @Test func `a member goes by the contact's name, else their nickname in the room`() async throws {
        let fixture = try await RoomSettingsFixture.connected(lists: ["member": [
            "bob@example.com", "carol@example.com", "dave@example.com", "erin@example.com"
        ]])
        fixture.server.setNicknames(["bob@example.com": "bobby", "carol@example.com": "caz", "dave@example.com": "dav"])
        for (jid, name) in [("bob@example.com", "Bob\nBuilder"), ("carol@example.com", " ")] {
            try await fixture.store.upsertContact(Contact(
                id: UUID(), accountID: fixture.accountID, jid: #require(BareJID.parse(jid)), name: name, subscription: .both,
                groups: [], isBlocked: false, createdAt: Date()
            ))
        }
        try await fixture.environment.rosterService.loadContacts(for: fixture.accountID)

        await fixture.state.load()

        #expect(fixture.state.memberRows.map(\.name) == ["Bob Builder", "caz", "dav", nil])
        await fixture.tearDown()
    }

    @Test(arguments: ["conference.example.com", "not an address"])
    func `Add refuses an entry that is not a person's address and stages nothing`(typed: String) async throws {
        let fixture = try await RoomSettingsFixture.connected(lists: ["owner": ["alice@example.com"]])
        let state = fixture.state
        await state.load()

        state.newAddress = typed
        state.addAddress()

        #expect(state.staged.isEmpty)
        #expect(state.addressError?.contains(typed) == true)
        #expect(state.newAddress == typed)
        #expect(state.memberRows.map(\.jid) == ["alice@example.com"])
        await fixture.tearDown()
    }

    // MARK: - Loading

    @Test(arguments: [RoomRequest.configLoad, .memberLoad("outcast")])
    func `a failed load shows its error in place of the content it was loading`(failing: RoomRequest) async throws {
        let fixture = try await RoomSettingsFixture.connected(lists: ["owner": ["alice@example.com"]])
        fixture.server.refuse(failing)
        let state = fixture.state

        await state.load()

        #expect(!state.isLoading)
        #expect((state.configError != nil) == (failing == .configLoad))
        #expect(state.form.fields.isEmpty == (failing == .configLoad))
        #expect(state.canSave == (failing != .configLoad))
        #expect((state.membersError != nil) == (failing != .configLoad))
        #expect(state.baseline.isEmpty == (failing != .configLoad))
        await fixture.tearDown()
    }

    // MARK: - Submitted configuration

    @Test(arguments: [false, true])
    func `Save sends the server's other options as they were, without the owner and admin lists or an untouched password`(touchesPassword: Bool) async throws {
        let fixture = try await RoomSettingsFixture.connected(lists: ["owner": ["alice@example.com"]], form: openfireForm())
        let state = fixture.state
        await state.load()
        let loaded = state.form
        state.form.setValues(["Frog Pond"], forVariable: "muc#roomconfig_roomname")
        if touchesPassword {
            state.form.setValues(["ribbit"], forVariable: "muc#roomconfig_roomsecret")
            state.isSecretTouched = true
        }

        await state.save()

        let submit = try #require(await fixture.sentRequests().first { RoomRequest(stanza: $0) == .configSubmit })
        #expect(submit.contains("var=\"FORM_TYPE\""))
        #expect(submit.contains("<value>Frog Pond</value>"))
        #expect(!submit.contains("muc#roomconfig_roomowners"))
        #expect(!submit.contains("muc#roomconfig_roomadmins"))
        #expect(submit.contains("var=\"muc#roomconfig_roomsecret\"") == touchesPassword)
        let submitted = try #require(state.submittedConfig)
        let unknown = loaded.fields.filter { $0.isUserEditable && $0.option == nil }
        #expect(unknown.count == 8)
        for field in unknown {
            #expect(submitted.fields.first { $0.id == field.id }?.values == field.values, "\(field.displayLabel)")
            #expect(submit.contains("var=\"\(field.variable ?? "")\""), "\(field.displayLabel)")
        }
        await fixture.tearDown()
    }

    @Test func `an empty required option under More Options keeps Save disabled until it has a value`() async throws {
        let maxUsers = "muc#roomconfig_maxusers"
        let fixture = try await RoomSettingsFixture.connected(lists: ["owner": ["alice@example.com"]], form: openfireForm(requiredEmpty: [maxUsers]))
        let state = fixture.state
        await state.load()

        #expect(state.moreOptionsFieldIDs.contains(.variable(maxUsers)))
        #expect(!state.canSave)
        state.form.setValues(["30"], forVariable: maxUsers)
        #expect(state.canSave)
        await fixture.tearDown()
    }

    @Test func `an empty required owner or admin list does not keep Save disabled`() async throws {
        let lists: Set = ["muc#roomconfig_roomowners", "muc#roomconfig_roomadmins"]
        let fixture = try await RoomSettingsFixture.connected(lists: ["owner": ["alice@example.com"]], form: openfireForm(requiredEmpty: lists))
        let state = fixture.state
        await state.load()

        #expect(!state.form.hasRequiredValues)
        #expect(state.canSave)
        await fixture.tearDown()
    }

    // MARK: - Password

    @Test func `typing a password turns the requirement on, and clearing it turns the requirement off`() async throws {
        let fixture = try await RoomSettingsFixture.connected(lists: ["owner": ["alice@example.com"]], form: openfireForm())
        let state = fixture.state
        await state.load()
        #expect(!state.form.canRemoveRoomSecret)

        for (typed, isProtected) in [("ribbit", "1"), ("croak", "1"), ("", "0")] {
            state.setPassword(typed)
            let submission = state.form.roomEditorSubmission(untouchedSecret: !state.isSecretTouched)
            #expect(submission.values(of: .roomsecret) == [typed], "\(typed)")
            #expect(submission.values(of: .passwordprotectedroom) == [isProtected], "\(typed)")
        }
        await fixture.tearDown()
    }

    @Test func `setting the empty password a withheld password's field already shows touches nothing`() async throws {
        let fixture = try await RoomSettingsFixture.connected(lists: ["owner": ["alice@example.com"]], form: roomForm([
            "<field var=\"muc#roomconfig_passwordprotectedroom\" type=\"boolean\"><value>1</value></field>",
            "<field var=\"muc#roomconfig_roomsecret\" type=\"text-private\"/>"
        ]))
        let state = fixture.state
        await state.load()
        #expect(state.form.isRoomSecretWithheld)

        state.setPassword("")

        #expect(!state.isSecretTouched)
        #expect(state.form.isRoomSecretWithheld)
        let submission = state.form.roomEditorSubmission(untouchedSecret: !state.isSecretTouched)
        #expect(submission.values(of: .roomsecret) == nil)
        #expect(submission.values(of: .passwordprotectedroom) == ["1"])
        await fixture.tearDown()
    }

    @Test func `Remove Password on a password the server withheld sends an empty password with the requirement off`() async throws {
        let fixture = try await RoomSettingsFixture.connected(lists: ["owner": ["alice@example.com"]], form: roomForm([
            "<field var=\"muc#roomconfig_passwordprotectedroom\" type=\"boolean\"><value>1</value></field>",
            "<field var=\"muc#roomconfig_roomsecret\" type=\"text-private\"/>"
        ]))
        let state = fixture.state
        await state.load()
        #expect(state.form.canRemoveRoomSecret)
        #expect(state.form.roomEditorSubmission(untouchedSecret: !state.isSecretTouched).values(of: .roomsecret) == nil)

        state.removePassword()

        #expect(!state.form.canRemoveRoomSecret)
        #expect(!state.form.isRoomSecretWithheld)
        let submission = state.form.roomEditorSubmission(untouchedSecret: !state.isSecretTouched)
        #expect(submission.values(of: .roomsecret) == [""])
        #expect(submission.values(of: .passwordprotectedroom) == ["0"])
        await state.save()
        let submit = try #require(await fixture.sentRequests().first { RoomRequest(stanza: $0) == .configSubmit })
        #expect(submit.contains("var=\"muc#roomconfig_roomsecret\""))
        await fixture.tearDown()
    }

    @Test func `a password the server withheld and the form requires offers no Remove Password`() async throws {
        let fixture = try await RoomSettingsFixture.connected(lists: ["owner": ["alice@example.com"]], form: roomForm([
            "<field var=\"muc#roomconfig_passwordprotectedroom\" type=\"boolean\"><value>1</value></field>",
            "<field var=\"muc#roomconfig_roomsecret\" type=\"text-private\"><required/></field>"
        ]))
        let state = fixture.state
        await state.load()

        #expect(state.form.isRoomSecretWithheld)
        #expect(!state.form.canRemoveRoomSecret)
        await fixture.tearDown()
    }

    // MARK: - Rows

    @Test(arguments: RowLayoutCase.all)
    func `each editable field gets one row, and More Options holds the ones no row of their own shows`(_ testCase: RowLayoutCase) async throws {
        let fixture = try await RoomSettingsFixture.connected(lists: ["owner": ["alice@example.com"]], form: roomForm(testCase.fields))
        let state = fixture.state
        await state.load()
        #expect(state.form.fields.count == testCase.fields.count + 1)

        #expect(state.historyFieldID == testCase.historyField.map(RoomConfigField.FieldID.variable))
        #expect(state.moreOptionsFieldIDs == testCase.moreOptions.map(RoomConfigField.FieldID.variable))
        for option in testCase.hiddenOptions {
            #expect(state.form.field(option) == nil, "\(option)")
            #expect(!state.form.containsAny(of: [option]), "\(option)")
        }
        // Hidden fields still go back to the server as they came, except a password, which stays out while untouched.
        let submitted = state.form.roomEditorSubmission(untouchedSecret: true).fields.map(\.id)
        #expect(submitted == state.form.fields.filter { $0.option != .roomsecret }.map(\.id))
        await fixture.tearDown()
    }

    // MARK: - Destroy

    @Test(arguments: [false, true])
    func `Destroy closes the window, and deletes the room's history only when asked to`(includeHistory: Bool) async throws {
        let fixture = try await RoomSettingsFixture.connected(lists: ["owner": ["alice@example.com"]])
        try await fixture.storeRoomWithMessage()
        let state = fixture.state
        await state.load()

        await state.destroy(includeHistory: includeHistory)

        #expect(await fixture.sentRequests().map(RoomRequest.init(stanza:)) == [.destroy])
        #expect(fixture.dismissals == 1)
        #expect(state.actionError == nil)
        #expect(fixture.lateFailures.isEmpty)
        #expect(await fixture.transcripts.messages.isEmpty == includeHistory)
        let room = await fixture.store.conversations.first
        #expect((room == nil) == includeHistory)
        #expect(room?.isListed != true)
        await fixture.tearDown()
    }

    @Test func `a refused Destroy shows in the window and changes nothing on this Mac`() async throws {
        let fixture = try await RoomSettingsFixture.connected(lists: ["owner": ["alice@example.com"]])
        try await fixture.storeRoomWithMessage()
        let state = fixture.state
        await state.load()
        fixture.server.refuse(.destroy)

        await state.destroy(includeHistory: true)

        #expect(state.actionError != nil)
        #expect(!state.isBusy)
        #expect(fixture.dismissals == 0)
        #expect(fixture.lateFailures.isEmpty)
        #expect(await fixture.transcripts.messages.count == 1)
        let room = try #require(await fixture.store.conversations.first)
        #expect(room.isListed)
        #expect(room.roomDestruction == nil)
        await fixture.tearDown()
    }

    @Test(arguments: [(true, false), (false, true), (true, true)])
    func `what fails after the room is destroyed closes the window and is reported once`(failsBookmark: Bool, failsHistory: Bool) async throws {
        let fixture = try await RoomSettingsFixture.connected(lists: ["owner": ["alice@example.com"]], bookmarksRoom: failsBookmark)
        try await fixture.storeRoomWithMessage()
        let historyError = CocoaError(.fileWriteNoPermission)
        if failsHistory { await fixture.transcripts.setDeleteTranscriptsError(historyError) }
        let state = fixture.state
        await state.load()

        await state.destroy(includeHistory: true)

        #expect(fixture.dismissals == 1)
        #expect(state.actionError == nil)
        try #require(fixture.lateFailures.count == 1)
        let expected = [
            failsBookmark ? "Its bookmark could not be updated: \(BookmarksError.privateStorageUnsupported.localizedDescription)" : nil,
            failsHistory ? "Its history could not be deleted: \(historyError.localizedDescription)" : nil
        ].compactMap(\.self)
        #expect(fixture.lateFailures[0].localizedDescription == "The room was destroyed. " + expected.joined(separator: "\n"))
        await fixture.tearDown()
    }

    @Test func `a destroyed room that stays listed is reported as such when its history is kept`() async throws {
        let fixture = try await RoomSettingsFixture.connected(lists: ["owner": ["alice@example.com"]])
        try await fixture.storeRoomWithMessage()
        let storeError = CocoaError(.fileWriteNoPermission)
        await fixture.store.setUpdateConversationError(storeError)
        let state = fixture.state
        await state.load()

        await state.destroy(includeHistory: false)

        try #require(fixture.lateFailures.count == 1)
        #expect(
            fixture.lateFailures[0].localizedDescription
                == "The room was destroyed. It could not be removed from the list: \(storeError.localizedDescription)"
        )
        await fixture.tearDown()
    }

    // MARK: - Closing without saving

    @Test func `closing a room this app just created accepts the defaults once, and nothing once a submit cleared the mark`() async throws {
        let fixture = try await RoomSettingsFixture.connected(lists: ["owner": ["alice@example.com"]])
        try await fixture.markNewlyCreated()
        let state = fixture.state
        await state.load()
        await fixture.transport.clearSentBytes()

        await state.finishWithoutSaving()

        #expect(await fixture.sentRequests().map(RoomRequest.init(stanza:)) == [.acceptDefaults])
        #expect(!state.isRoomNewlyCreated)
        let reopened = fixture.makeState()
        await reopened.load()
        await fixture.transport.clearSentBytes()
        await reopened.finishWithoutSaving()
        #expect(await fixture.sentRequests().isEmpty)
        #expect(fixture.dismissals == 2)
        #expect(fixture.lateFailures.isEmpty)
        await fixture.tearDown()
    }

    @Test func `closing a second window after the first one saved the new room sends nothing`() async throws {
        let fixture = try await RoomSettingsFixture.connected(lists: ["owner": ["alice@example.com"]])
        try await fixture.markNewlyCreated()
        let first = fixture.state
        let second = fixture.makeState()
        await first.load()
        await second.load()

        await first.save()
        await fixture.transport.clearSentBytes()
        await second.finishWithoutSaving()

        #expect(await fixture.sentRequests().isEmpty)
        #expect(fixture.dismissals == 2)
        await fixture.tearDown()
    }

    @Test func `a room created again while its window is open reloads, and the next Save resubmits the configuration`() async throws {
        let fixture = try await RoomSettingsFixture.connected(lists: ["owner": ["alice@example.com"], "member": ["bob@example.com"]])
        let state = fixture.state
        await state.load()
        state.pick(.set(.admin), for: "bob@example.com")
        fixture.server.refuse(.roleChange("bob@example.com"))
        await state.save()
        #expect(state.submittedConfig != nil)

        fixture.server.setLists(["owner": ["alice@example.com"]])
        try await fixture.markNewlyCreated()
        await state.newlyCreatedMarkChanged(from: false, to: true)

        #expect(state.staged.isEmpty)
        #expect(state.submittedConfig == nil)
        #expect(state.baseline == ["alice@example.com": .owner])
        await fixture.transport.clearSentBytes()
        await state.save()
        #expect(await fixture.sentRequests().map(RoomRequest.init(stanza:)) == [.configSubmit])
        #expect(!state.isRoomNewlyCreated)
        #expect(fixture.dismissals == 1)
        await fixture.tearDown()
    }

    @Test func `Cancel dismisses the window once, and the onDisappear after it does nothing`() async throws {
        let fixture = try await RoomSettingsFixture.connected(lists: ["owner": ["alice@example.com"]])
        let state = fixture.state
        await state.load()
        await fixture.transport.clearSentBytes()

        await state.finishWithoutSaving()
        state.windowClosed = true
        await state.finishWithoutSaving()

        #expect(fixture.dismissals == 1)
        #expect(state.completion == .finishing)
        #expect(!state.isWriting)
        #expect(await fixture.sentRequests().isEmpty)
        await fixture.tearDown()
    }

    @Test(arguments: [RoomRequest.configSubmit, .destroy])
    func `closing the window leaves a running Save or Destroy the outcome, and neither its failure nor a later close unlocks the room`(
        inFlight: RoomRequest
    ) async throws {
        let fixture = try await RoomSettingsFixture.connected(lists: ["owner": ["alice@example.com"]])
        try await fixture.markNewlyCreated()
        let state = fixture.state
        await state.load()
        await fixture.transport.clearSentBytes()
        await fixture.transport.blockSends { RoomRequest(stanza: $0) == inFlight }

        let action = Task { inFlight == .destroy ? await state.destroy(includeHistory: false) : await state.save() }
        await fixture.transport.waitForBlockedSend()
        #expect(state.isWriting)
        state.windowClosed = true
        await state.finishWithoutSaving()
        #expect(await fixture.sentRequests().isEmpty)
        fixture.server.refuse(inFlight)
        await fixture.transport.releaseBlockedSends()
        await action.value
        await state.finishWithoutSaving()

        #expect(await fixture.sentRequests().map(RoomRequest.init(stanza:)) == [inFlight])
        #expect(fixture.lateFailures.count == 1)
        #expect(!(fixture.lateFailures.first is RoomSettingsFailure))
        #expect(state.isRoomNewlyCreated)
        #expect(fixture.dismissals == 0)
        await fixture.tearDown()
    }

    @Test func `a late Save failure on a room this app just created sends no empty submit, and the next window still unlocks it`() async throws {
        let fixture = try await RoomSettingsFixture.connected(lists: ["owner": ["alice@example.com"]])
        try await fixture.markNewlyCreated()
        let state = fixture.state
        await state.load()
        await fixture.transport.clearSentBytes()
        await fixture.transport.blockSends { RoomRequest(stanza: $0) == .configSubmit }

        let saving = Task { await state.save() }
        await fixture.transport.waitForBlockedSend()
        state.windowClosed = true
        fixture.server.refuse(.configSubmit)
        await fixture.transport.releaseBlockedSends()
        await saving.value

        #expect(fixture.lateFailures.count == 1)
        #expect(await fixture.sentRequests().map(RoomRequest.init(stanza:)) == [.configSubmit])
        #expect(state.isRoomNewlyCreated)

        let reopened = fixture.makeState()
        await reopened.load()
        await fixture.transport.clearSentBytes()
        await reopened.finishWithoutSaving()
        #expect(await fixture.sentRequests().map(RoomRequest.init(stanza:)) == [.acceptDefaults])
        #expect(fixture.lateFailures.count == 1)
        await fixture.tearDown()
    }
}

/// Role changes staged on a room listing `lists` by affiliation, and the order Save must send them in. Alice, the
/// account, is an owner.
struct RoleOrderCase: CustomTestStringConvertible {
    let testDescription: String
    let lists: [String: [String]]
    var added: [String] = []
    let picks: [String: RoomSettingsWindowState.StagedRole]
    let expectedOrder: [String]
    let expectedBaseline: [String: RoomAffiliation]

    static let all = [
        RoleOrderCase(
            testDescription: "an owner demoting themselves to Member while banning someone else",
            lists: ["owner": ["alice@example.com"], "member": ["bob@example.com"]],
            picks: ["alice@example.com": .set(.member), "bob@example.com": .set(.outcast)],
            expectedOrder: ["bob@example.com", "alice@example.com"],
            expectedBaseline: ["alice@example.com": .member, "bob@example.com": .outcast]
        ),
        RoleOrderCase(
            testDescription: "an added ban alongside a grant",
            lists: ["owner": ["alice@example.com"], "member": ["bob@example.com"]],
            added: ["dave@example.com"],
            picks: ["bob@example.com": .set(.admin), "dave@example.com": .set(.outcast)],
            expectedOrder: ["bob@example.com", "dave@example.com"],
            expectedBaseline: ["alice@example.com": .owner, "bob@example.com": .admin, "dave@example.com": .outcast]
        ),
        RoleOrderCase(
            testDescription: "an unban alongside a demotion",
            lists: ["owner": ["alice@example.com"], "admin": ["bob@example.com"], "outcast": ["eve@example.com"]],
            picks: ["bob@example.com": .set(.member), "eve@example.com": .remove],
            expectedOrder: ["eve@example.com", "bob@example.com"],
            expectedBaseline: ["alice@example.com": .owner, "bob@example.com": .member]
        ),
        RoleOrderCase(
            testDescription: "raises by the rank they move to, then lowerings, then the user's own change",
            lists: ["owner": ["alice@example.com"], "member": ["bob@example.com"], "outcast": ["eve@example.com"]],
            added: [" Carol@Example.com "],
            picks: ["alice@example.com": .set(.member), "bob@example.com": .set(.outcast), "eve@example.com": .remove],
            expectedOrder: ["carol@example.com", "eve@example.com", "bob@example.com", "alice@example.com"],
            expectedBaseline: ["alice@example.com": .member, "bob@example.com": .outcast, "carol@example.com": .member]
        )
    ]
}

/// A room form's fields, and where the Settings window shows them.
struct RowLayoutCase: CustomTestStringConvertible {
    let testDescription: String
    let fields: [String]
    let historyField: String?
    var moreOptions: [String] = []
    /// Standard options the form sends hidden, which get no row anywhere.
    var hiddenOptions: [RoomConfigOption] = []

    static let all = [
        RowLayoutCase(
            testDescription: "Prosody's history count alone",
            fields: [field("muc#roomconfig_roomname", "text-single"), field("muc#roomconfig_defaulthistorymessages", "text-single")],
            historyField: "muc#roomconfig_defaulthistorymessages"
        ),
        RowLayoutCase(
            testDescription: "both history fields",
            fields: [field("muc#roomconfig_defaulthistorymessages", "text-single"), field("muc#maxhistoryfetch", "text-single")],
            historyField: "muc#maxhistoryfetch",
            moreOptions: ["muc#roomconfig_defaulthistorymessages"]
        ),
        RowLayoutCase(
            testDescription: "a password requirement without a password field",
            fields: [field("muc#roomconfig_passwordprotectedroom", "boolean"), field("muc#roomconfig_membersonly", "boolean")],
            historyField: nil,
            moreOptions: ["muc#roomconfig_passwordprotectedroom"]
        ),
        RowLayoutCase(
            testDescription: "standard options sent hidden",
            fields: [
                field("muc#roomconfig_roomname", "hidden"), field("muc#roomconfig_membersonly", "hidden"),
                field("muc#maxhistoryfetch", "hidden"), field("muc#roomconfig_defaulthistorymessages", "text-single"),
                field("muc#roomconfig_whois", "hidden"), field("x-custom_option", "hidden"),
                field("muc#roomconfig_roomsecret", "hidden"), field("muc#roomconfig_passwordprotectedroom", "boolean")
            ],
            historyField: "muc#roomconfig_defaulthistorymessages",
            moreOptions: ["muc#roomconfig_passwordprotectedroom"],
            hiddenOptions: [.roomname, .membersonly, .maxhistoryfetch, .whois, .roomsecret]
        )
    ]

    private static func field(_ variable: String, _ type: String) -> String {
        "<field var=\"\(variable)\" type=\"\(type)\"><value>0</value></field>"
    }
}

/// A request the window sends the room, as the fixture's room tells them apart.
enum RoomRequest: Hashable {
    case configLoad
    case memberLoad(String)
    /// A configuration submit carrying fields.
    case configSubmit
    /// An empty configuration submit, which accepts the server's defaults.
    case acceptDefaults
    case destroy
    case roleChange(String)

    init?(stanza: String) {
        guard stanza.hasPrefix("<iq"), stanza.contains("to=\"\(roomJID)\"") else { return nil }
        let isSet = stanza.contains("type=\"set\"")
        if stanza.contains("muc#owner") {
            if !isSet {
                self = .configLoad
            } else if stanza.contains("<destroy") {
                self = .destroy
            } else {
                self = stanza.contains("<field") ? .configSubmit : .acceptDefaults
            }
            return
        }
        guard stanza.contains("muc#admin"), let request = isSet
            ? itemJID(in: stanza).map(Self.roleChange)
            : quotedValue(after: "affiliation=\"", in: stanza).map(Self.memberLoad)
        else { return nil }
        self = request
    }
}

/// The room's side of the conversation: it answers each request with its lists and form, or refuses those a test
/// names. It also answers for Alice's own server, which keeps the bookmarks but not in private, so none can be written.
private final class RoomServer: Sendable {
    private struct Behavior {
        var lists: [String: [String]]
        /// The registered nicknames by address.
        var nicknames: [String: String] = [:]
        var refusals: Set<RoomRequest> = []
    }

    private let behavior: Mutex<Behavior>
    private let form: String
    /// Whether Alice has an auto-join bookmark of the room.
    private let bookmarksRoom: Bool

    init(lists: [String: [String]], form: String, bookmarksRoom: Bool) {
        self.behavior = Mutex(Behavior(lists: lists))
        self.form = form
        self.bookmarksRoom = bookmarksRoom
    }

    func refuse(_ request: RoomRequest) {
        behavior.withLock { _ = $0.refusals.insert(request) }
    }

    func accept(_ request: RoomRequest) {
        behavior.withLock { _ = $0.refusals.remove(request) }
    }

    func setLists(_ lists: [String: [String]]) {
        behavior.withLock { $0.lists = lists }
    }

    func setNicknames(_ nicknames: [String: String]) {
        behavior.withLock { $0.nicknames = nicknames }
    }

    /// The room's answer to one of the window's requests, or the account's server's answer to a request for its
    /// bookmarks or features. Nil for anything else.
    func reply(to stanza: String) -> String? {
        guard let id = quotedValue(after: " id=\"", in: stanza) else { return nil }
        if let payload = accountPayload(for: stanza) {
            return "<iq type=\"result\" id=\"\(id)\">\(payload)</iq>"
        }
        guard let request = RoomRequest(stanza: stanza) else { return nil }
        let behavior = behavior.withLock { $0 }
        guard !behavior.refusals.contains(request) else {
            return "<iq type=\"error\" id=\"\(id)\" from=\"\(roomJID)\"><error type=\"auth\"><forbidden xmlns=\"urn:ietf:params:xml:ns:xmpp-stanzas\"/></error></iq>"
        }
        let payload = switch request {
        case .configLoad:
            "<query xmlns=\"http://jabber.org/protocol/muc#owner\">\(form)</query>"
        case let .memberLoad(affiliation):
            "<query xmlns=\"http://jabber.org/protocol/muc#admin\">"
                + (behavior.lists[affiliation] ?? []).map { jid in
                    let nickname = behavior.nicknames[jid].map { " nick=\"\($0)\"" } ?? ""
                    return "<item affiliation=\"\(affiliation)\" jid=\"\(jid)\"\(nickname)/>"
                }.joined()
                + "</query>"
        case .configSubmit, .acceptDefaults, .destroy, .roleChange:
            ""
        }
        return "<iq type=\"result\" id=\"\(id)\" from=\"\(roomJID)\">\(payload)</iq>"
    }

    private func accountPayload(for stanza: String) -> String? {
        if stanza.contains("<items "), stanza.contains(XMPPNamespaces.bookmarks2) {
            let bookmark = "<item id=\"\(roomJID)\"><conference xmlns=\"\(XMPPNamespaces.bookmarks2)\" autojoin=\"true\"/></item>"
            return "<pubsub xmlns=\"http://jabber.org/protocol/pubsub\"><items node=\"\(XMPPNamespaces.bookmarks2)\">\(bookmarksRoom ? bookmark : "")</items></pubsub>"
        }
        if stanza.contains(XMPPNamespaces.discoInfo), stanza.contains("to=\"alice@example.com\"") {
            return "<query xmlns=\"\(XMPPNamespaces.discoInfo)\"/>"
        }
        return nil
    }
}

/// Alice, connected over a `MockTransport`, owning a room that answers its configuration and affiliation requests.
@MainActor
private final class RoomSettingsFixture {
    static let defaultForm = """
    <x xmlns="jabber:x:data" type="form">\
    <field var="FORM_TYPE" type="hidden"><value>http://jabber.org/protocol/muc#roomconfig</value></field>\
    <field var="muc#roomconfig_roomname" type="text-single" label="Title"><value>Pond Club</value></field>\
    </x>
    """

    let transport: MockTransport
    let server: RoomServer
    let store: MockPersistenceStore
    let transcripts: MockTranscriptStore
    let environment: AppEnvironment
    let accountID: UUID
    private(set) var dismissals = 0
    /// Whether the window still counted as writing at each dismissal, which would make the real window refuse it.
    private(set) var writingAtDismissal: [Bool] = []
    private(set) var lateFailures: [any Error] = []
    private(set) lazy var state = makeState()

    private init(
        transport: MockTransport, server: RoomServer, store: MockPersistenceStore, transcripts: MockTranscriptStore,
        environment: AppEnvironment, accountID: UUID
    ) {
        self.transport = transport
        self.server = server
        self.store = store
        self.transcripts = transcripts
        self.environment = environment
        self.accountID = accountID
    }

    /// Returns once the account's bookmarks are settled, which destroying a room waits for.
    static func connected(
        lists: [String: [String]], form: String = defaultForm, bookmarksRoom: Bool = false
    ) async throws -> RoomSettingsFixture {
        let transport = MockTransport()
        let server = RoomServer(lists: lists, form: form, bookmarksRoom: bookmarksRoom)
        await transport.autoReply { server.reply(to: $0) }
        let store = MockPersistenceStore()
        let transcripts = MockTranscriptStore()
        let environment = AppEnvironment(
            store: store, transcripts: transcripts, credentialStore: NullCredentialStore(),
            clientFactory: MockXMPPClientFactory(transport: transport, modules: [ServiceDiscoveryModule(), PEPModule(), MUCModule()])
        )
        // The room answers no join, and Destroy is refused while one waits for its answer.
        environment.bookmarksService.autoJoinEnabled = false
        let id = try await environment.accountService.createAccount(jidString: "alice@example.com")
        try await MockServerSession(transport: transport).connect(environment, accountID: id)
        try await eventually { environment.bookmarksService.isBookmarkListSettled(accountID: id) }
        return RoomSettingsFixture(
            transport: transport, server: server, store: store, transcripts: transcripts, environment: environment, accountID: id
        )
    }

    /// Stores the room with one message in its history.
    func storeRoomWithMessage() async throws {
        let conversation = try Conversation(
            id: UUID(), accountID: accountID, jid: #require(BareJID.parse(roomJID)), type: .groupchat, isMuted: false, unreadCount: 0,
            createdAt: Date()
        )
        await store.addConversation(conversation)
        await transcripts.addMessage(ChatMessage(
            id: UUID(), conversationID: conversation.id, fromJID: "bob", body: "history", timestamp: Date(), isOutgoing: false,
            isDelivered: false, isEdited: false, type: "groupchat"
        ))
        try await environment.chatService.loadConversations(for: accountID)
    }

    /// A Room Settings window's state for the room. `state` holds the first one, and a test calls this again for a
    /// second window.
    func makeState() -> RoomSettingsWindowState {
        RoomSettingsWindowState(
            ref: RoomSettingsRef(accountID: accountID, roomJID: roomJID),
            environment: environment,
            dismiss: { [unowned self] in
                dismissals += 1
                writingAtDismissal.append(state.isWriting)
            },
            reportLateFailure: { [unowned self] in lateFailures.append($0) }
        )
    }

    /// Records the room as one this app's join just created, as the server's join reply would.
    func markNewlyCreated() async throws {
        let room = try #require(BareJID.parse(roomJID))
        let occupancy = RoomOccupancy(nickname: "alice", occupants: [RoomOccupant(nickname: "alice", affiliation: .owner, role: .moderator)], subject: nil)
        await environment.chatService.handleEvent(.roomJoined(room: room, occupancy: occupancy, isNewlyCreated: true), accountID: accountID)
    }

    /// Every request that changes something on the server, in the order sent.
    func sentRequests() async -> [String] {
        await transport.sentBytes.map { String(decoding: $0, as: UTF8.self) }.filter { stanza in
            switch RoomRequest(stanza: stanza) {
            case .configSubmit, .acceptDefaults, .destroy, .roleChange: true
            case .configLoad, .memberLoad, nil: false
            }
        }
    }

    func tearDown() async {
        await environment.accountService.disconnect(accountID: accountID)
        await environment.shutdown(within: .seconds(2))
    }
}

/// The room configuration form Openfire's daily build sends for a new room, with `requiredEmpty`'s fields marked
/// required and left without a value.
private func openfireForm(requiredEmpty: Set<String> = []) -> String {
    func field(_ variable: String, _ type: String, _ label: String, _ values: [String], options: [(String, String)] = []) -> String {
        let isRequiredEmpty = requiredEmpty.contains(variable)
        return "<field var=\"\(variable)\" type=\"\(type)\" label=\"\(label)\">"
            + (isRequiredEmpty ? "<required/>" : values.map { "<value>\($0)</value>" }.joined())
            + options.map { "<option label=\"\($0.0)\"><value>\($0.1)</value></option>" }.joined()
            + "</field>"
    }
    func fixed(_ text: String) -> String {
        "<field type=\"fixed\"><value>\(text)</value></field>"
    }
    let roles = [("Moderator", "moderator"), ("Participant", "participant"), ("Visitor", "visitor")]
    let fields = [
        "<field var=\"FORM_TYPE\" type=\"hidden\"><value>http://jabber.org/protocol/muc#roomconfig</value></field>",
        field("muc#roomconfig_roomname", "text-single", "Room Name", ["pond"]),
        field("muc#roomconfig_roomdesc", "text-single", "Description", ["pond"]),
        field("muc#roomconfig_changesubject", "boolean", "Allow Occupants to Change Subject", ["0"]),
        field("muc#roomconfig_maxusers", "list-single", "Maximum Room Occupants", ["30"], options: ["10", "20", "30", "40", "50"].map { ($0, $0) } + [("None", "0")]),
        field("muc#roomconfig_presencebroadcast", "list-multi", "Roles for Which Presence is Broadcast", roles.map(\.1), options: roles),
        field("muc#roomconfig_publicroom", "boolean", "List Room in Directory", ["1"]),
        field("muc#roomconfig_persistentroom", "boolean", "Room is Persistent", ["0"]),
        field("{http://igniterealtime.org}muc#roomconfig_retireondel", "boolean", "Retire room name on deletion to prevent reuse", ["0"]),
        field("muc#roomconfig_moderatedroom", "boolean", "Room is Moderated", ["0"]),
        field("muc#roomconfig_membersonly", "boolean", "Room is Members-only", ["0"]),
        fixed("Note: by default, only admins can send invitations in a members-only room."),
        field("muc#roomconfig_allowinvites", "boolean", "Allow Occupants to Invite Others", ["0"]),
        field("muc#roomconfig_passwordprotectedroom", "boolean", "Password Required to Enter Room", ["0"]),
        fixed("If a password is required to enter this room, you must specify the password below."),
        field("muc#roomconfig_roomsecret", "text-private", "Password", []),
        field("muc#roomconfig_whois", "list-single", "Role that May Discover Real JIDs of Occupants", ["anyone"], options: [("Moderator", "moderators"), ("Anyone", "anyone")]),
        field("muc#roomconfig_allowpm", "list-single", "Allowed to Send Private Messages", ["anyone"], options: [
            ("Anyone", "anyone"), ("Moderator", "moderators"), ("Participant", "participants"), ("None", "none")
        ]),
        field("muc#roomconfig_enablelogging", "boolean", "Log Room Conversations", ["1"]),
        field("{http://igniterealtime.org}muc#roomconfig_preservehistondel", "boolean", "Preserve Chat History on Room Deletion", ["1"]),
        field("x-muc#roomconfig_reservednick", "boolean", "Only login with registered nickname", ["0"]),
        field("x-muc#roomconfig_canchangenick", "boolean", "Allow Occupants to change nicknames", ["1"]),
        fixed("Allow Users to register with the room"),
        field("x-muc#roomconfig_registration", "boolean", "Allow Users to register with the room", ["1"]),
        fixed("You may specify administrators of this room. Please provide one JID per line."),
        field("muc#roomconfig_roomadmins", "jid-multi", "Room Admins", []),
        fixed("You may specify additional owners for this room. Please provide one JID per line."),
        field("muc#roomconfig_roomowners", "jid-multi", "Room Owners", ["alice@example.com"])
    ]
    return "<x xmlns=\"jabber:x:data\" type=\"form\"><title>Room configuration</title>\(fields.joined())</x>"
}

/// The address an affiliation change is for.
private func itemJID(in stanza: String) -> String? {
    guard let item = stanza.range(of: "<item") else { return nil }
    return quotedValue(after: "jid=\"", in: String(stanza[item.lowerBound...]))
}

/// A room configuration form holding `fields` after its form type.
private func roomForm(_ fields: [String]) -> String {
    "<x xmlns=\"jabber:x:data\" type=\"form\">"
        + "<field var=\"FORM_TYPE\" type=\"hidden\"><value>http://jabber.org/protocol/muc#roomconfig</value></field>"
        + fields.joined()
        + "</x>"
}

private extension DataFormInfo {
    /// The values of the field for `option`, or nil when the form leaves it out.
    func values(of option: RoomConfigOption) -> [String]? {
        fields.first { $0.option == option }?.values
    }

    mutating func setValues(_ values: [String], forVariable variable: String) {
        guard let index = fields.firstIndex(where: { $0.variable == variable }) else {
            Issue.record("The form has no \(variable)")
            return
        }
        fields[index].values = values
    }
}
