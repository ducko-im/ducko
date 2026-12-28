import DuckoTestSupport
import Foundation
import SwiftData
import Testing
@testable import DuckoCore
@testable import DuckoData
@testable import DuckoXMPP

struct SwiftDataPersistenceStoreTests {
    func makeStore() throws -> SwiftDataPersistenceStore {
        let container = try ModelContainerFactory.makeContainer(inMemory: true)
        return SwiftDataPersistenceStore(modelContainer: container)
    }

    /// A store on the same file whose saves all fail, while its context still holds what a failed write set.
    func readOnlyStore(at directory: URL) throws -> SwiftDataPersistenceStore {
        let readOnly = try ModelContainer(
            for: ModelContainerFactory.schema,
            configurations: [ModelConfiguration(url: directory.appendingPathComponent("default.store"), allowsSave: false)]
        )
        return SwiftDataPersistenceStore(modelContainer: readOnly)
    }

    func makeAccount(
        id: UUID = UUID(),
        jid: String = "user@example.com",
        isEnabled: Bool = true,
        connectOnLaunch: Bool = false
    ) -> Account {
        Account(
            id: id,
            jid: BareJID.parse(jid)!,
            isEnabled: isEnabled,
            connectOnLaunch: connectOnLaunch,
            createdAt: Date()
        )
    }

    func makeContact(
        id: UUID = UUID(),
        accountID: UUID,
        jid: String = "contact@example.com",
        groups: [String] = []
    ) -> Contact {
        Contact(
            id: id,
            accountID: accountID,
            jid: BareJID.parse(jid)!,
            subscription: .none,
            groups: groups,
            isBlocked: false,
            createdAt: Date()
        )
    }

    func makeConversation(
        id: UUID = UUID(),
        accountID: UUID,
        jid: String = "contact@example.com",
        type: Conversation.ConversationType = .chat
    ) -> Conversation {
        Conversation(
            id: id,
            accountID: accountID,
            jid: BareJID.parse(jid)!,
            type: type,
            isMuted: false,
            unreadCount: 0,
            createdAt: Date()
        )
    }

    // MARK: - Contacts

    struct Contacts {
        private let outer = SwiftDataPersistenceStoreTests()

        @Test
        func `Upsert and fetch contacts by account`() async throws {
            let store = try outer.makeStore()
            let account = outer.makeAccount()
            try await store.saveAccount(account)

            let contact = outer.makeContact(accountID: account.id, jid: "alice@example.com")
            try await store.upsertContact(contact)

            let fetched = try await store.fetchContacts(for: account.id)
            #expect(fetched.count == 1)
            #expect(fetched.first?.jid.description == "alice@example.com")
        }

        @Test
        func `Update existing contact`() async throws {
            let store = try outer.makeStore()
            let account = outer.makeAccount()
            try await store.saveAccount(account)

            var contact = outer.makeContact(accountID: account.id)
            try await store.upsertContact(contact)

            contact.name = "Alice"
            contact.subscription = .both
            try await store.upsertContact(contact)

            let fetched = try await store.fetchContacts(for: account.id)
            #expect(fetched.count == 1)
            #expect(fetched.first?.name == "Alice")
            #expect(fetched.first?.subscription == .both)
        }

        @Test
        func `Groups array round-trips`() async throws {
            let store = try outer.makeStore()
            let account = outer.makeAccount()
            try await store.saveAccount(account)

            let groups = ["Friends", "Work", "Family"]
            let contact = outer.makeContact(accountID: account.id, groups: groups)
            try await store.upsertContact(contact)

            let fetched = try await store.fetchContacts(for: account.id)
            #expect(fetched.first?.groups == groups)
        }

        @Test
        func `Fetch scoped to account`() async throws {
            let store = try outer.makeStore()
            let account1 = outer.makeAccount(jid: "user1@example.com")
            let account2 = outer.makeAccount(jid: "user2@example.com")
            try await store.saveAccount(account1)
            try await store.saveAccount(account2)

            let contact1 = outer.makeContact(accountID: account1.id, jid: "alice@example.com")
            let contact2 = outer.makeContact(accountID: account2.id, jid: "bob@example.com")
            try await store.upsertContact(contact1)
            try await store.upsertContact(contact2)

            let fetched1 = try await store.fetchContacts(for: account1.id)
            let fetched2 = try await store.fetchContacts(for: account2.id)
            #expect(fetched1.count == 1)
            #expect(fetched1.first?.jid.description == "alice@example.com")
            #expect(fetched2.count == 1)
            #expect(fetched2.first?.jid.description == "bob@example.com")
        }
    }

    // MARK: - Conversations

    struct Conversations {
        private let outer = SwiftDataPersistenceStoreTests()

        @Test(arguments: [false, true])
        func `Insert and update share mutable conversation fields`(imported: Bool) async throws {
            let store = try outer.makeStore()
            let account = outer.makeAccount()
            try await store.saveAccount(account)
            var conversation = outer.makeConversation(accountID: account.id, type: .groupchat)
            let createdAt = conversation.createdAt
            if imported { conversation.accountID = nil }
            conversation.importSourceJID = "archive@example.com"
            conversation.displayName = "Room"
            conversation.pinPosition = 7
            conversation.isMuted = true
            conversation.lastMessageDate = createdAt
            conversation.lastMessagePreview = "Preview"
            conversation.unreadCount = 3
            conversation.roomSubject = "Subject"
            conversation.roomNickname = "Self"
            conversation.roomOccupantID = "occupant-self"
            conversation.rejoinsOnConnect = true
            conversation.isListed = false
            conversation.roomDestruction = RoomDestruction(reason: "Moved", replacement: BareJID.parse("new@conference.example.com"))
            conversation.encryptionEnabled = true
            conversation.encryptionOptedOut = true
            conversation.plaintextRequest = PlaintextRequest(requester: "Other", reason: "No OMEMO here", isConfirmed: true)
            conversation.occupantNickname = "Other"
            conversation.lastReadTimestamp = createdAt
            conversation.lastReadMessageID = conversation.id
            try await store.upsertConversation(conversation)

            let inserted = try #require(try await store.fetchAllConversations().first)
            expectInsertedConversation(inserted, matches: conversation)

            conversation.accountID = account.id
            conversation.createdAt = createdAt.addingTimeInterval(100)
            conversation.occupantNickname = "Renamed"
            try await store.upsertConversation(conversation)
            let updated = try #require(try await store.fetchConversations(for: account.id).first)
            #expect(updated.accountID == account.id)
            #expect(updated.id == conversation.id)
            #expect(updated.createdAt == createdAt)
            #expect(updated.occupantNickname == "Renamed")
            #expect(updated.encryptionEnabled == true)

            clearOptionalFields(of: &conversation)
            try await store.upsertConversation(conversation)
            let cleared = try #require(try await store.fetchAllConversations().first)
            expectClearedConversation(cleared)
        }

        private func clearOptionalFields(of conversation: inout Conversation) {
            conversation.accountID = nil
            conversation.importSourceJID = nil
            conversation.displayName = nil
            conversation.pinPosition = nil
            conversation.lastMessageDate = nil
            conversation.lastMessagePreview = nil
            conversation.roomSubject = nil
            conversation.roomNickname = nil
            conversation.roomOccupantID = nil
            conversation.rejoinsOnConnect = false
            conversation.isListed = true
            conversation.roomDestruction = nil
            conversation.encryptionEnabled = false
            conversation.encryptionOptedOut = false
            conversation.plaintextRequest = nil
            conversation.occupantNickname = nil
            conversation.readPosition = nil
        }

        private func expectClearedConversation(_ cleared: Conversation) {
            #expect(cleared.accountID == nil)
            #expect(cleared.importSourceJID == nil)
            #expect(cleared.displayName == nil)
            #expect(cleared.pinPosition == nil)
            #expect(cleared.lastMessageDate == nil)
            #expect(cleared.lastMessagePreview == nil)
            #expect(cleared.roomSubject == nil)
            #expect(cleared.roomNickname == nil)
            #expect(cleared.roomOccupantID == nil)
            #expect(cleared.rejoinsOnConnect == false)
            #expect(cleared.isListed == true)
            #expect(cleared.roomDestruction == nil)
            #expect(cleared.encryptionEnabled == false)
            #expect(cleared.encryptionOptedOut == false)
            #expect(cleared.plaintextRequest == nil)
            #expect(cleared.occupantNickname == nil)
            #expect(cleared.lastReadTimestamp == nil)
            #expect(cleared.lastReadMessageID == nil)
        }

        private func expectInsertedConversation(_ inserted: Conversation, matches conversation: Conversation) {
            #expect(inserted.id == conversation.id)
            #expect(inserted.createdAt == conversation.createdAt)
            #expect(inserted.jid == conversation.jid)
            #expect(inserted.type == .groupchat)
            #expect(inserted.accountID == conversation.accountID)
            #expect(inserted.importSourceJID == conversation.importSourceJID)
            #expect(inserted.displayName == conversation.displayName)
            #expect(inserted.pinPosition == 7)
            #expect(inserted.isMuted == true)
            #expect(inserted.lastMessageDate == conversation.createdAt)
            #expect(inserted.lastMessagePreview == "Preview")
            #expect(inserted.unreadCount == 3)
            #expect(inserted.roomSubject == "Subject")
            #expect(inserted.roomNickname == "Self")
            #expect(inserted.roomOccupantID == "occupant-self")
            #expect(inserted.rejoinsOnConnect == true)
            #expect(inserted.isListed == false)
            #expect(inserted.roomDestruction == RoomDestruction(reason: "Moved", replacement: BareJID.parse("new@conference.example.com")))
            #expect(inserted.encryptionEnabled == true)
            #expect(inserted.encryptionOptedOut == true)
            #expect(inserted.plaintextRequest == PlaintextRequest(requester: "Other", reason: "No OMEMO here", isConfirmed: true))
            #expect(inserted.occupantNickname == "Other")
            #expect(inserted.readPosition == ReadPosition(messageID: conversation.id, timestamp: conversation.createdAt))
        }

        @Test
        func `Updating a conversation changes the stored row, not the caller's older copy of it`() async throws {
            let store = try outer.makeStore()
            let account = outer.makeAccount()
            try await store.saveAccount(account)
            var conversation = outer.makeConversation(accountID: account.id)
            conversation.unreadCount = 1
            try await store.upsertConversation(conversation)
            // What another writer stored after the caller last read the row.
            conversation.encryptionEnabled = true
            conversation.isMuted = true
            try await store.upsertConversation(conversation)

            let date = conversation.createdAt.addingTimeInterval(60)
            let updated = try await store.updateConversation(conversation.id) {
                $0.lastMessageDate = date
                $0.lastMessagePreview = "Hello"
                $0.unreadCount += 1
            }

            let stored = try #require(try await store.fetchConversations(for: account.id).first)
            #expect(updated?.unreadCount == 2)
            #expect(stored.lastMessageDate == date)
            #expect(stored.lastMessagePreview == "Hello")
            #expect(stored.unreadCount == 2)
            #expect(stored.encryptionEnabled)
            #expect(stored.isMuted)
        }

        @Test
        func `Updating a conversation can move it to another account`() async throws {
            let store = try outer.makeStore()
            let first = outer.makeAccount()
            let second = outer.makeAccount(jid: "other@example.com")
            try await store.saveAccount(first)
            try await store.saveAccount(second)
            let conversation = outer.makeConversation(accountID: first.id)
            try await store.upsertConversation(conversation)

            let secondID = second.id
            try await store.updateConversation(conversation.id) { $0.accountID = secondID }

            #expect(try await store.fetchConversations(for: first.id).isEmpty)
            #expect(try await store.fetchConversations(for: secondID).map(\.id) == [conversation.id])
        }

        @Test
        func `Missing parent rejects insertion but existing relationship reconciliation stays permissive`() async throws {
            let store = try outer.makeStore()
            var conversation = outer.makeConversation(accountID: UUID())
            await #expect(throws: PersistenceStoreError.self) {
                try await store.upsertConversation(conversation)
            }
            #expect(try await store.fetchAllConversations().isEmpty)

            conversation.accountID = nil
            try await store.upsertConversation(conversation)
            conversation.accountID = UUID()
            try await store.upsertConversation(conversation)
            let updated = try #require(try await store.fetchAllConversations().first)
            #expect(updated.id == conversation.id)
            #expect(updated.accountID == nil)
        }

        @Test
        func `Upsert and fetch conversations`() async throws {
            let store = try outer.makeStore()
            let account = outer.makeAccount()
            try await store.saveAccount(account)

            let conversation = outer.makeConversation(accountID: account.id)
            try await store.upsertConversation(conversation)

            let fetched = try await store.fetchConversations(for: account.id)
            #expect(fetched.count == 1)
            #expect(fetched.first?.id == conversation.id)
        }

        @Test(arguments: [
            Conversation.ConversationType.chat,
            Conversation.ConversationType.groupchat
        ])
        func `Conversation type round-trips`(type: Conversation.ConversationType) async throws {
            let store = try outer.makeStore()
            let account = outer.makeAccount()
            try await store.saveAccount(account)

            let conversation = outer.makeConversation(accountID: account.id, type: type)
            try await store.upsertConversation(conversation)

            let fetched = try await store.fetchConversations(for: account.id)
            #expect(fetched.first?.type == type)
        }

        @Test
        func `Last message date and preview update`() async throws {
            let store = try outer.makeStore()
            let account = outer.makeAccount()
            try await store.saveAccount(account)

            var conversation = outer.makeConversation(accountID: account.id)
            try await store.upsertConversation(conversation)

            let now = Date()
            conversation.lastMessageDate = now
            conversation.lastMessagePreview = "Hello!"
            try await store.upsertConversation(conversation)

            let fetched = try await store.fetchConversations(for: account.id)
            #expect(fetched.first?.lastMessagePreview == "Hello!")
        }

        @Test
        func `Fetch single conversation by JID and type`() async throws {
            let store = try outer.makeStore()
            let account = outer.makeAccount()
            try await store.saveAccount(account)

            let chat = outer.makeConversation(accountID: account.id, jid: "alice@example.com", type: .chat)
            let room = outer.makeConversation(accountID: account.id, jid: "room@conference.example.com", type: .groupchat)
            try await store.upsertConversation(chat)
            try await store.upsertConversation(room)

            let fetchedRoom = try await store.fetchConversation(jid: "room@conference.example.com", type: .groupchat, accountID: account.id, importSourceJID: nil)
            #expect(fetchedRoom?.id == room.id)

            let fetchedChat = try await store.fetchConversation(jid: "alice@example.com", type: .chat, accountID: account.id, importSourceJID: nil)
            #expect(fetchedChat?.id == chat.id)
        }

        @Test
        func `Fetch conversation returns nil when not found`() async throws {
            let store = try outer.makeStore()
            let account = outer.makeAccount()
            try await store.saveAccount(account)

            let result = try await store.fetchConversation(jid: "nobody@example.com", type: .chat, accountID: account.id, importSourceJID: nil)
            #expect(result == nil)
        }

        @Test
        func `Finding or inserting returns the stored conversation with the same address, type and occupant`() async throws {
            let store = try outer.makeStore()
            let account = outer.makeAccount()
            try await store.saveAccount(account)
            let chat = outer.makeConversation(accountID: account.id)
            let room = outer.makeConversation(accountID: account.id, type: .groupchat)
            var privateChat = outer.makeConversation(accountID: account.id)
            privateChat.occupantNickname = "bob"

            for candidate in [chat, room, privateChat] {
                #expect(try await store.findOrInsertConversation(candidate).id == candidate.id)
            }
            let again = outer.makeConversation(accountID: account.id)

            #expect(try await store.findOrInsertConversation(again).id == chat.id)
            #expect(try await store.fetchConversations(for: account.id).count == 3)
        }

        /// A disconnect cancels the handler of a message that arrived, while a `ducko` command holds the lock.
        @Test
        func `A cancelled caller that cannot have the store's lock still inserts`() async throws {
            try await withTemporaryDirectory { directory in
                let container = try ModelContainerFactory.makeContainer(at: directory)
                let store = SwiftDataPersistenceStore(modelContainer: container)
                let account = outer.makeAccount()
                try await store.saveAccount(account)
                let held = try #require(try await StoreLock.acquire(for: container))
                defer { held.release() }
                let candidate = outer.makeConversation(accountID: account.id)

                let insertion = Task { try await store.findOrInsertConversation(candidate) }
                insertion.cancel()

                #expect(try await insertion.value.id == candidate.id)
                #expect(try await store.fetchConversations(for: account.id).map(\.id) == [candidate.id])
            }
        }

        /// The app and the CLI share the store, and both receive a new contact's first message.
        @Test
        func `Two stores over one file that insert the same chat at once end with one`() async throws {
            try await withTemporaryDirectory { directory in
                let account = outer.makeAccount()
                let app = try SwiftDataPersistenceStore(modelContainer: ModelContainerFactory.makeContainer(at: directory))
                try await app.saveAccount(account)
                let cli = try SwiftDataPersistenceStore(modelContainer: ModelContainerFactory.makeContainer(at: directory))

                for index in 0 ..< 10 {
                    let jid = "contact\(index)@example.com"
                    async let first = app.findOrInsertConversation(outer.makeConversation(accountID: account.id, jid: jid))
                    async let second = cli.findOrInsertConversation(outer.makeConversation(accountID: account.id, jid: jid))
                    #expect(try await first.id == second.id)
                }

                #expect(try await app.fetchConversations(for: account.id).count == 10)
            }
        }

        @Test
        func `Delete conversation removes only the target conversation`() async throws {
            let store = try outer.makeStore()
            let account = outer.makeAccount()
            try await store.saveAccount(account)

            let target = outer.makeConversation(accountID: account.id, jid: "alice@example.com")
            let other = outer.makeConversation(accountID: account.id, jid: "bob@example.com")
            try await store.upsertConversation(target)
            try await store.upsertConversation(other)

            try await store.deleteConversation(target.id)

            let remaining = try await store.fetchConversations(for: account.id)
            #expect(remaining.count == 1)
            #expect(remaining.first?.id == other.id)
        }

        @Test
        func `A conversation record that never set its listing reads back as listed`() async throws {
            let container = try ModelContainerFactory.makeContainer(inMemory: true)
            let context = ModelContext(container)
            context.insert(ConversationRecord(id: UUID(), jid: "room@conference.example.com", type: "groupchat"))
            try context.save()

            let stored = try #require(try await SwiftDataPersistenceStore(modelContainer: container).fetchAllConversations().first)

            #expect(stored.isListed)
        }

        @Test
        func `A destroyed room whose replacement no longer parses reads back as destroyed without one`() async throws {
            let container = try ModelContainerFactory.makeContainer(inMemory: true)
            let context = ModelContext(container)
            let record = ConversationRecord(id: UUID(), jid: "room@conference.example.com", type: "groupchat")
            record.isRoomDestroyed = true
            record.replacementRoomJID = "@conference.example.com"
            context.insert(record)
            try context.save()

            let stored = try #require(try await SwiftDataPersistenceStore(modelContainer: container).fetchAllConversations().first)

            #expect(stored.roomDestruction == RoomDestruction(reason: nil, replacement: nil))
        }

        @Test
        func `A delete whose save fails leaves the conversation fetchable`() async throws {
            try await withTemporaryDirectory { directory in
                let account = outer.makeAccount()
                let conversation = outer.makeConversation(accountID: account.id)
                let writable = try SwiftDataPersistenceStore(modelContainer: ModelContainerFactory.makeContainer(at: directory))
                try await writable.saveAccount(account)
                try await writable.upsertConversation(conversation)
                let store = try outer.readOnlyStore(at: directory)

                await #expect(throws: (any Error).self) { try await store.deleteConversation(conversation.id) }

                #expect(try await store.fetchConversations(for: account.id).map(\.id) == [conversation.id])
            }
        }

        @Test
        func `Delete conversation is a no-op for an unknown id`() async throws {
            let store = try outer.makeStore()
            let account = outer.makeAccount()
            try await store.saveAccount(account)

            let conversation = outer.makeConversation(accountID: account.id)
            try await store.upsertConversation(conversation)

            try await store.deleteConversation(UUID())

            let remaining = try await store.fetchConversations(for: account.id)
            #expect(remaining.count == 1)
            #expect(remaining.first?.id == conversation.id)
        }

        @Test
        func `Updating a conversation does not insert a missing row`() async throws {
            let store = try outer.makeStore()
            let account = outer.makeAccount()
            try await store.saveAccount(account)

            // A conversation that was never persisted (or was deleted) must not be
            // recreated — the guard against resurrecting a deleted room.
            let ghost = outer.makeConversation(accountID: account.id)
            let updated = try await store.updateConversation(ghost.id) { $0.unreadCount = 7 }

            #expect(updated == nil)
            let fetched = try await store.fetchConversations(for: account.id)
            #expect(fetched.isEmpty)
        }
    }

    // MARK: - Account Cleanup

    struct AccountCleanup {
        private let outer = SwiftDataPersistenceStoreTests()

        @Test
        func `Unlink conversations restores importSourceJID`() async throws {
            let store = try outer.makeStore()
            let account = outer.makeAccount()
            try await store.saveAccount(account)

            let conversation = outer.makeConversation(accountID: account.id)
            try await store.upsertConversation(conversation)

            try await store.unlinkConversations(for: account.id, restoreImportSourceJID: "user@example.com")

            let linked = try await store.fetchConversations(for: account.id)
            #expect(linked.isEmpty)

            let all = try await store.fetchAllConversations()
            #expect(all.count == 1)
            #expect(all.first?.accountID == nil)
            #expect(all.first?.importSourceJID == "user@example.com")
        }

        @Test
        func `Unlink then re-link round trip`() async throws {
            let store = try outer.makeStore()
            let account = outer.makeAccount()
            try await store.saveAccount(account)

            let conversation = outer.makeConversation(accountID: account.id)
            try await store.upsertConversation(conversation)

            try await store.unlinkConversations(for: account.id, restoreImportSourceJID: "user@example.com")

            // Verify conversations are discoverable by importSourceJID
            let imported = try await store.fetchConversations(importSourceJID: "user@example.com")
            #expect(imported.count == 1)
            #expect(imported.first?.id == conversation.id)
        }

        @Test
        func `Delete conversations removes only target account`() async throws {
            let store = try outer.makeStore()
            let account1 = outer.makeAccount(jid: "user1@example.com")
            let account2 = outer.makeAccount(jid: "user2@example.com")
            try await store.saveAccount(account1)
            try await store.saveAccount(account2)

            let conv1 = outer.makeConversation(accountID: account1.id, jid: "alice@example.com")
            let conv2 = outer.makeConversation(accountID: account2.id, jid: "bob@example.com")
            try await store.upsertConversation(conv1)
            try await store.upsertConversation(conv2)

            try await store.deleteConversations(for: account1.id)

            let remaining = try await store.fetchAllConversations()
            #expect(remaining.count == 1)
            #expect(remaining.first?.id == conv2.id)
        }

        @Test
        func `Delete contacts removes only target account`() async throws {
            let store = try outer.makeStore()
            let account1 = outer.makeAccount(jid: "user1@example.com")
            let account2 = outer.makeAccount(jid: "user2@example.com")
            try await store.saveAccount(account1)
            try await store.saveAccount(account2)

            let contact1 = outer.makeContact(accountID: account1.id, jid: "alice@example.com")
            let contact2 = outer.makeContact(accountID: account2.id, jid: "bob@example.com")
            try await store.upsertContact(contact1)
            try await store.upsertContact(contact2)

            try await store.deleteContacts(for: account1.id)

            let remaining1 = try await store.fetchContacts(for: account1.id)
            let remaining2 = try await store.fetchContacts(for: account2.id)
            #expect(remaining1.isEmpty)
            #expect(remaining2.count == 1)
            #expect(remaining2.first?.id == contact2.id)
        }
    }

    // MARK: - Edge Cases

    struct EdgeCases {
        private let outer = SwiftDataPersistenceStoreTests()

        @Test
        func `Fetch on empty store returns empty array`() async throws {
            let store = try outer.makeStore()
            let accounts = try await store.fetchAccounts()
            let contacts = try await store.fetchContacts(for: UUID())
            let conversations = try await store.fetchConversations(for: UUID())
            #expect(accounts.isEmpty)
            #expect(contacts.isEmpty)
            #expect(conversations.isEmpty)
        }

        @Test
        func `Delete nonexistent account is no-op`() async throws {
            let store = try outer.makeStore()
            try await store.deleteAccount(UUID())
        }
    }
}
