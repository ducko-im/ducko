import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

/// Covers the lifecycle-purge wiring that lives at the `AppEnvironment` seam.
enum AppEnvironmentPurgeTests {
    @MainActor
    private static func makeEnvironment(store: MockPersistenceStore) -> AppEnvironment {
        AppEnvironment(store: store, transcripts: MockTranscriptStore(), credentialStore: NullCredentialStore(), omemoStore: MockOMEMOStore())
    }

    struct DispatchCancellation {
        @Test
        @MainActor
        func `user-initiated disconnect cancels a queued roster event so it can't repopulate the cleared cache`() async throws {
            let store = MockPersistenceStore()
            let env = AppEnvironmentPurgeTests.makeEnvironment(store: store)

            let accountID = try await env.accountService.createAccount(jidString: "alice@example.com")
            let peer = try #require(BareJID(localPart: "bob", domainPart: "example.com"))
            // Seed a contact so the roster event, if it ran, would publish a non-empty merge.
            try await store.upsertContact(Contact(id: UUID(), accountID: accountID, jid: peer, subscription: .both, groups: [], isBlocked: false, createdAt: Date()))

            // Queue a roster-loaded fan-out task through the real dispatch closure, then disconnect before it
            // runs. `disconnect` has no client to await here, so its synchronous prefix cancels the task first.
            let fixture = RosterServiceFixture(store: store, service: env.rosterService)
            try await fixture.prepare(accountID: accountID)
            env.accountService.onEvent?(.rosterUpdated(RosterUpdate(receipt: 1, origin: .initial, contents: .snapshot([RosterItem(jid: peer, name: "Bob", subscription: .both)]), version: nil)), accountID)
            await env.accountService.disconnect(accountID: accountID)

            // Let the cancelled task attempt to run; it must bail at its top-level `Task.isCancelled` check
            // rather than fetch + republish the just-purged cache.
            for _ in 0 ..< 20 {
                await Task.yield()
            }
            #expect(env.rosterService.groups.isEmpty)
        }
    }

    struct AvatarIsolation {
        @Test
        @MainActor
        func `disconnect purges only the disconnected account's avatar hash`() async throws {
            let store = MockPersistenceStore()
            let env = AppEnvironmentPurgeTests.makeEnvironment(store: store)

            let aliceID = try await env.accountService.createAccount(jidString: "alice@example.com")
            let bobID = try await env.accountService.createAccount(jidString: "bob@example.com")
            env.avatarService.setOwnAvatarHashForTesting("hash-alice", accountID: aliceID)
            env.avatarService.setOwnAvatarHashForTesting("hash-bob", accountID: bobID)

            await env.accountService.disconnect(accountID: aliceID)

            // Per-account isolation: Alice's hash is gone, Bob's survives.
            #expect(env.avatarService.ownAvatarHash(for: aliceID) == nil)
            #expect(env.avatarService.ownAvatarHash(for: bobID) == "hash-bob")
        }

        @Test
        @MainActor
        func `deleteAccount purges only the deleted account's avatar hash`() async throws {
            let store = MockPersistenceStore()
            let env = AppEnvironmentPurgeTests.makeEnvironment(store: store)

            let aliceID = try await env.accountService.createAccount(jidString: "alice@example.com")
            let bobID = try await env.accountService.createAccount(jidString: "bob@example.com")
            env.avatarService.setOwnAvatarHashForTesting("hash-alice", accountID: aliceID)
            env.avatarService.setOwnAvatarHashForTesting("hash-bob", accountID: bobID)

            try await env.accountService.deleteAccount(aliceID)

            #expect(env.avatarService.ownAvatarHash(for: aliceID) == nil)
            #expect(env.avatarService.ownAvatarHash(for: bobID) == "hash-bob")
        }
    }
}

@MainActor
extension AppEnvironmentPurgeTests {
    enum Teardown: CaseIterable {
        case disconnect
        case disable
        /// A disable whose refresh of the accounts afterwards fails.
        case disableFailingRefresh
        case delete

        @MainActor
        func run(on env: AppEnvironment, store: MockPersistenceStore, accountID: UUID) async throws {
            switch self {
            case .disconnect:
                await env.accountService.disconnect(accountID: accountID)
            case .disable:
                try await env.accountService.applySetting(.isEnabled(false), to: accountID)
            case .disableFailingRefresh:
                // The write went through, so the failed refresh is not reported as a failed disable.
                await store.setFetchAccountsError(CancellationError())
                try await env.accountService.applySetting(.isEnabled(false), to: accountID)
                await store.setFetchAccountsError(nil)
            case .delete:
                try await env.accountService.deleteAccount(accountID)
            }
        }
    }

    /// A disconnect keeps the account's contacts listed, shown offline. A disable takes them off the list but keeps
    /// what open chats show, and a delete drops that too.
    @Test(arguments: Teardown.allCases)
    static func `composed teardown clears the feature caches for only its account`(teardown: Teardown) async throws {
        let store = MockPersistenceStore()
        let env = makeEnvironment(store: store)
        let first = try await seedCaches(env, store: store, name: "first")
        let second = try await seedCaches(env, store: store, name: "second")
        await assertCaches(env, account: first, present: true, listed: true, shown: true)
        await assertCaches(env, account: second, present: true, listed: true, shown: true)
        try await teardown.run(on: env, store: store, accountID: first.id)
        await assertCaches(env, account: first, present: false, listed: teardown == .disconnect, shown: teardown != .delete)
        await assertCaches(env, account: second, present: true, listed: true, shown: true)
        await env.shutdown(within: .seconds(2))
    }

    /// The disable itself marks the account disabled, so a load that starts later, even after a failed refresh of the
    /// accounts, leaves it off the list.
    @Test(arguments: [Teardown.disable, .disableFailingRefresh])
    static func `a contact-list load after a disable keeps the account off the list`(teardown: Teardown) async throws {
        let store = MockPersistenceStore()
        let env = makeEnvironment(store: store)
        let account = try await seedCaches(env, store: store, name: "first")
        try await teardown.run(on: env, store: store, accountID: account.id)

        try await env.rosterService.loadContacts(for: account.id)

        #expect(env.rosterService.contact(jidString: account.peer.description, accountID: account.id) == nil)
        await env.shutdown(within: .seconds(2))
    }

    @Test(arguments: Teardown.allCases)
    static func `a requested teardown clears the account's encryption setup notice`(teardown: Teardown) async throws {
        let store = MockPersistenceStore()
        let env = makeEnvironment(store: store)
        let account = try await seedCaches(env, store: store, name: "first")
        env.omemoService.receiveSetupEvent(.omemoSetupChanged(.incomplete), accountID: account.id)
        env.omemoService.dismissSetupProblem(accountID: account.id, conversationJID: "room@example.com")
        #expect(env.omemoService.setupProblem(accountID: account.id, conversationJID: account.peer.description) == .incomplete)

        try await teardown.run(on: env, store: store, accountID: account.id)

        #expect(env.omemoService.setupProblem(accountID: account.id, conversationJID: account.peer.description) == nil)
        // Only a delete forgets what the user dismissed.
        #expect((env.omemoService.dismissedSetupProblems[account.id] != nil) == (teardown != .delete))
        await env.shutdown(within: .seconds(2))
    }

    @Test(arguments: Teardown.allCases)
    static func `only a delete forgets whom the account's room messages left out`(teardown: Teardown) async throws {
        let store = MockPersistenceStore()
        let env = makeEnvironment(store: store)
        let account = try await seedCaches(env, store: store, name: "first")
        let room = try Conversation(
            id: UUID(), accountID: account.id, jid: #require(BareJID.parse("room@conference.example.com")), type: .groupchat,
            isMuted: false, unreadCount: 0, encryptionEnabled: true, createdAt: Date()
        )
        let leftOut = LeftOutDevices(people: [LeftOutDevices.Person(jid: "bob@example.com", undecidedDeviceIDs: [], hasApprovedDevice: false)])
        await env.omemoService.noteDevicesLeftOut(leftOut, in: room)

        try await teardown.run(on: env, store: store, accountID: account.id)

        let kept = env.omemoService.leftOutDevices(inRoom: room.jid.description, accountID: account.id)
        #expect(kept == (teardown == .delete ? nil : leftOut))
        await env.shutdown(within: .seconds(2))
    }

    @Test
    static func `disconnect cancels suspended roster dispatch before it can restore cache or store state`() async throws {
        let store = MockPersistenceStore()
        let env = makeEnvironment(store: store)
        let id = try await env.accountService.createAccount(jidString: "alice@example.com")
        let peer = try #require(BareJID.parse("bob@example.com"))
        let entered = AsyncSemaphore()
        let release = AsyncSemaphore()
        let fixture = RosterServiceFixture(store: store, service: env.rosterService)
        try await fixture.prepare(accountID: id)
        await store.installRosterApplyGate(entered: entered, release: release)
        env.accountService.onEvent?(.rosterUpdated(RosterUpdate(receipt: 1, origin: .initial, contents: .snapshot([RosterItem(jid: peer, name: "Bob", subscription: .both)]), version: nil)), id)
        let arrival = try await boundedOutcome { await entered.wait() }
        guard arrival != nil else {
            await release.signal()
            await env.shutdown(within: .seconds(2))
            Issue.record("Roster dispatch never reached the controlled store read")
            return
        }
        await env.accountService.disconnect(accountID: id)
        await release.signal()
        await env.shutdown(within: .seconds(2))
        #expect(env.rosterService.groups.isEmpty)
        #expect(await store.contacts.isEmpty)
        #expect(env.bookmarksService.bookmarks.isEmpty)
        #expect(env.avatarService.ownAvatarHash(for: id) == nil)
    }

    @Test(arguments: [true, false])
    static func `removing an account takes its chats and unread messages away at once`(includeHistory: Bool) async throws {
        let store = MockPersistenceStore()
        let env = makeEnvironment(store: store)
        let removedID = try await seedUnreadChat(env, store: store, jidString: "first@example.com", unreadCount: 3)
        let keptID = try await seedUnreadChat(env, store: store, jidString: "second@example.com", unreadCount: 2)
        #expect(env.chatService.openConversations.badgedUnreadTotal == 5)

        await env.removeAccount(removedID, includeHistory: includeHistory)

        #expect(env.chatService.openConversations.map(\.accountID) == [keptID])
        #expect(env.chatService.openConversations.badgedUnreadTotal == 2)
        await env.shutdown(within: .seconds(2))
    }

    /// The chats stay loaded while the account is disabled, and a load that ends afterwards does not show them.
    @Test(arguments: [Teardown.disable, .disableFailingRefresh])
    static func `a disabled account's chats and unread messages are not shown until it is enabled again`(teardown: Teardown) async throws {
        let store = MockPersistenceStore()
        let env = makeEnvironment(store: store)
        let disabledID = try await seedUnreadChat(env, store: store, jidString: "first@example.com", unreadCount: 3)
        let keptID = try await seedUnreadChat(env, store: store, jidString: "second@example.com", unreadCount: 2)
        #expect(env.chatService.shownConversations.badgedUnreadTotal == 5)

        try await teardown.run(on: env, store: store, accountID: disabledID)
        #expect(env.chatService.shownConversations.map(\.accountID) == [keptID])

        try await env.chatService.loadConversations(for: disabledID)
        #expect(env.chatService.shownConversations.map(\.accountID) == [keptID])

        try await env.accountService.applySetting(.isEnabled(true), to: disabledID)
        #expect(env.chatService.shownConversations.badgedUnreadTotal == 5)
        await env.shutdown(within: .seconds(2))
    }

    @Test static func `an account that could not be deleted keeps its chats`() async throws {
        let store = MockPersistenceStore()
        let env = makeEnvironment(store: store)
        let accountID = try await seedUnreadChat(env, store: store, jidString: "first@example.com", unreadCount: 3)
        await store.setDeleteAccountError(CancellationError())

        await #expect(throws: CancellationError.self) { try await env.accountService.deleteAccount(accountID) }

        #expect(env.chatService.shownConversations.badgedUnreadTotal == 3)
        await env.shutdown(within: .seconds(2))
    }

    /// An account with one unread chat, loaded as Contacts loads it.
    private static func seedUnreadChat(
        _ env: AppEnvironment, store: MockPersistenceStore, jidString: String, unreadCount: Int
    ) async throws -> UUID {
        let id = try await env.accountService.createAccount(jidString: jidString)
        let peer = try #require(BareJID.parse("peer@example.com"))
        try await store.upsertConversation(Conversation(
            id: UUID(), accountID: id, jid: peer, type: .chat, isMuted: false, unreadCount: unreadCount, createdAt: Date()
        ))
        try await env.chatService.loadConversations(for: id)
        return id
    }

    private static func seedCaches(_ env: AppEnvironment, store: MockPersistenceStore, name: String) async throws -> (id: UUID, peer: BareJID) {
        let id = try await env.accountService.createAccount(jidString: "\(name)@example.com")
        let peer = try #require(BareJID.parse("\(name)-peer@example.com"))
        try await store.upsertContact(Contact(id: UUID(), accountID: id, jid: peer, subscription: .both, groups: [], isBlocked: false, createdAt: Date()))
        try await env.rosterService.loadContacts(for: id)
        await env.presenceService.handleEvent(.presenceSubscriptionRequest(from: peer), accountID: id)
        await env.chatService.handleEvent(.roomInviteReceived(RoomInvite(room: peer, from: .bare(peer))), accountID: id)
        env.chatService.learnChatStateUse(of: .contact(peer), uses: false, accountID: id)
        env.bookmarksService.setBookmarksForTesting([RoomBookmark(jidString: peer.description)], accountID: id)
        env.avatarService.setOwnAvatarHashForTesting(name, accountID: id)
        env.profileService.setOwnProfileForTesting(ProfileInfo(), accountID: id)
        await env.omemoService.installAccountJIDForTesting("\(name)@example.com", accountID: id.uuidString)
        await env.omemoService.mergeSeenDevices(
            [42: SeenDeviceRecord(deviceID: 42, lastClassification: .healthy, staleStreak: 0, hasObservedHealthy: true)],
            accountID: id.uuidString
        )
        return (id, peer)
    }

    /// `listed` is whether the contact list shows the account's contact. `shown` covers what a disconnect keeps and a
    /// delete drops: the account's contact and your profile, which open chats and the Contacts header still show; the
    /// OMEMO seen-device classifications; and which peers send no chat states.
    private static func assertCaches(_ env: AppEnvironment, account: (id: UUID, peer: BareJID), present: Bool, listed: Bool, shown: Bool) async {
        #expect((env.rosterService.contact(jidString: account.peer.description, accountID: account.id) != nil) == listed)
        #expect((env.rosterService.knownContact(jidString: account.peer.description, accountID: account.id) != nil) == shown)
        #expect(env.presenceService.pendingSubscriptionRequests(accountID: account.id).contains(account.peer) == present)
        #expect(env.chatService.pendingInvites.contains { $0.accountID == account.id } == present)
        #expect(env.bookmarksService.bookmarks.contains { $0.jidString == account.peer.description } == present)
        #expect((env.avatarService.ownAvatarHash(for: account.id) != nil) == present)
        #expect((env.profileService.ownProfile(for: account.id) != nil) == shown)
        #expect(await env.omemoService.loadSeenDevices(accountID: account.id.uuidString).isEmpty == !shown)
        #expect(env.chatService.sendsChatStates(to: .contact(account.peer), accountID: account.id) == !shown)
    }
}
