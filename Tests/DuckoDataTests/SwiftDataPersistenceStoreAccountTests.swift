import DuckoTestSupport
import Foundation
import SwiftData
import Testing
@testable import DuckoCore
@testable import DuckoData
@testable import DuckoXMPP

extension SwiftDataPersistenceStoreTests {
    struct Accounts {
        private let outer = SwiftDataPersistenceStoreTests()

        @Test
        func `Insert and update share all mutable account fields`() async throws {
            let store = try outer.makeStore()
            var account = outer.makeAccount()
            let createdAt = account.createdAt
            account.displayName = "Imported account"
            account.isEnabled = false
            account.connectOnLaunch = true
            account.host = "xmpp.example.com"
            account.port = 5223
            account.resource = "desktop"
            account.requireTLS = false
            account.rosterVersion = "v1"
            account.certificateFingerprint = "AA:BB"
            account.allowsPLAIN = true
            account.importedFrom = "Adium"
            try await store.saveAccount(account)

            let inserted = try #require(try await store.fetchAccounts().first)
            expectInsertedAccount(inserted, matches: account)

            account.certificateFingerprint = "CC:DD"
            account.importedFrom = "Other"
            account.createdAt = createdAt.addingTimeInterval(100)
            try await store.saveAccount(account)
            let updated = try #require(try await store.fetchAccounts().first)
            #expect(updated.certificateFingerprint == "CC:DD")
            #expect(updated.importedFrom == "Other")
            #expect(updated.id == account.id)
            #expect(updated.createdAt == createdAt)

            account.displayName = nil
            account.host = nil
            account.port = nil
            account.resource = nil
            account.rosterVersion = nil
            account.certificateFingerprint = nil
            account.allowsPLAIN = false
            account.importedFrom = nil
            try await store.saveAccount(account)
            let cleared = try #require(try await store.fetchAccounts().first)
            #expect(cleared.displayName == nil)
            #expect(cleared.host == nil)
            #expect(cleared.port == nil)
            #expect(cleared.resource == nil)
            #expect(cleared.rosterVersion == "v1")
            #expect(cleared.certificateFingerprint == nil)
            #expect(cleared.allowsPLAIN)
            #expect(cleared.importedFrom == nil)
        }

        @Test
        func `insertAccount saves a new address and refuses one already stored`() async throws {
            let store = try outer.makeStore()
            let first = outer.makeAccount()
            let second = outer.makeAccount(jid: "User@Example.com")

            #expect(try await store.insertAccount(first))
            #expect(try await !store.insertAccount(second))

            #expect(try await store.fetchAccounts().map(\.id) == [first.id])
        }

        /// Accounts saved in the order given, a second apart.
        private func saveAccounts(_ jids: [String], to store: SwiftDataPersistenceStore) async throws -> [Account] {
            var saved: [Account] = []
            for (offset, jid) in jids.enumerated() {
                var account = outer.makeAccount(jid: jid)
                account.createdAt = Date(timeIntervalSince1970: 1000 + Double(offset))
                try await store.saveAccount(account)
                saved.append(account)
            }
            return saved
        }

        @Test
        func `setAccountOrder puts listed accounts first and the rest after them in their order`() async throws {
            let store = try outer.makeStore()
            let accounts = try await saveAccounts(["a@example.com", "b@example.com", "c@example.com"], to: store)

            try await store.setAccountOrder([accounts[2].id, UUID(), accounts[0].id, accounts[2].id])

            #expect(try await store.fetchAccounts().map(\.id) == [accounts[2].id, accounts[0].id, accounts[1].id])
        }

        @Test
        func `A new account joins the end of a changed order`() async throws {
            let store = try outer.makeStore()
            let accounts = try await saveAccounts(["a@example.com", "b@example.com", "c@example.com"], to: store)
            try await store.setAccountOrder([accounts[1].id, accounts[0].id, accounts[2].id])

            let added = outer.makeAccount(jid: "d@example.com")
            #expect(try await store.insertAccount(added))

            #expect(try await store.fetchAccounts().map(\.id) == [accounts[1].id, accounts[0].id, accounts[2].id, added.id])
        }

        @Test
        func `Accounts stored before they had an order keep the order they were added in`() async throws {
            try await withTemporaryDirectory { directory in
                // Sorting on the place alone returns accounts on the same place in no fixed order. Eight accounts, inserted
                // newest first, make a chance match unlikely, so only the tiebreak on when they were added passes.
                let addedAt = (0 ..< 8).reversed().map { Date(timeIntervalSince1970: 1000 + Double($0)) }
                let ids = addedAt.map { _ in UUID() }
                do {
                    let container = try ModelContainer(
                        for: Schema([PositionlessSchema.AccountRecord.self]),
                        configurations: [ModelConfiguration(url: directory.appendingPathComponent("default.store"))]
                    )
                    let context = ModelContext(container)
                    for (index, id) in ids.enumerated() {
                        context.insert(PositionlessSchema.AccountRecord(id: id, jid: "user\(index)@example.com", createdAt: addedAt[index]))
                    }
                    try context.save()
                }
                let store = try SwiftDataPersistenceStore(modelContainer: ModelContainerFactory.makeContainer(at: directory))

                #expect(try await store.fetchAccounts().map(\.id) == ids.reversed())

                let added = outer.makeAccount(jid: "new@example.com")
                #expect(try await store.insertAccount(added))
                #expect(try await store.fetchAccounts().map(\.id) == ids.reversed() + [added.id])
            }
        }

        @Test
        func `setAccountOrder keeps the stored order when its save fails`() async throws {
            try await withTemporaryDirectory { directory in
                let writable = try SwiftDataPersistenceStore(modelContainer: ModelContainerFactory.makeContainer(at: directory))
                let accounts = try await saveAccounts(["a@example.com", "b@example.com"], to: writable)
                let store = try outer.readOnlyStore(at: directory)

                await #expect(throws: (any Error).self) { try await store.setAccountOrder([accounts[1].id, accounts[0].id]) }

                // The same context's fetch returns its unsaved changes, so it reads what the next save would write.
                #expect(try await store.fetchAccounts().map(\.id) == accounts.map(\.id))
                let reopened = try SwiftDataPersistenceStore(modelContainer: ModelContainerFactory.makeContainer(at: directory))
                #expect(try await reopened.fetchAccounts().map(\.id) == accounts.map(\.id))
            }
        }

        @Test
        func `saveAccount leaves the account order as stored`() async throws {
            let store = try outer.makeStore()
            var accounts = try await saveAccounts(["a@example.com", "b@example.com"], to: store)
            try await store.setAccountOrder([accounts[1].id, accounts[0].id])

            accounts[1].displayName = "Renamed"
            try await store.saveAccount(accounts[1])

            #expect(try await store.fetchAccounts().map(\.id) == [accounts[1].id, accounts[0].id])
        }

        @Test
        func `setAllowsPLAIN sets and clears the permission`() async throws {
            let store = try outer.makeStore()
            let account = outer.makeAccount()
            try await store.saveAccount(account)

            try await store.setAllowsPLAIN(true, accountID: account.id)
            #expect(try await store.fetchAccounts().first?.allowsPLAIN == true)

            try await store.setAllowsPLAIN(false, accountID: account.id)
            #expect(try await store.fetchAccounts().first?.allowsPLAIN == false)
        }

        @Test
        func `setSignInMethod stores the method`() async throws {
            let store = try outer.makeStore()
            let account = outer.makeAccount()
            try await store.saveAccount(account)

            try await store.setSignInMethod(.browser, accountID: account.id)

            #expect(try await store.fetchAccounts().first?.signInMethod == .browser)
        }

        @Test
        func `A stale save keeps a sign-in method set since`() async throws {
            let store = try outer.makeStore()
            var account = outer.makeAccount()
            try await store.saveAccount(account)
            try await store.setSignInMethod(.browser, accountID: account.id)

            account.displayName = "Renamed"
            #expect(account.signInMethod == .password)
            try await store.saveAccount(account)

            let saved = try #require(try await store.fetchAccounts().first)
            #expect(saved.signInMethod == .browser)
            #expect(saved.displayName == "Renamed")
        }

        @Test
        func `A setting write and a fingerprint write each leave the other columns as stored`() async throws {
            let store = try outer.makeStore()
            let account = outer.makeAccount()
            try await store.saveAccount(account)
            try await store.setCertificateFingerprint("fingerprint", accountID: account.id)
            try await store.setSignInMethod(.browser, accountID: account.id)
            _ = try await store.applyRosterMutation(RosterMutation(accountID: account.id, contents: .snapshot([]), version: "v1"))

            try await store.updateAccountSetting(.endpoint(host: "xmpp.example.com", port: 5223), accountID: account.id)
            try await store.updateAccountSetting(.requireTLS(false), accountID: account.id)

            let afterSettings = try #require(try await store.fetchAccounts().first)
            #expect(afterSettings.host == "xmpp.example.com")
            #expect(afterSettings.port == 5223)
            #expect(!afterSettings.requireTLS)
            #expect(afterSettings.certificateFingerprint == "fingerprint")
            #expect(afterSettings.signInMethod == .browser)
            #expect(afterSettings.rosterVersion == "v1")

            try await store.setCertificateFingerprint("renewed", accountID: account.id)

            let afterFingerprint = try #require(try await store.fetchAccounts().first)
            #expect(afterFingerprint.certificateFingerprint == "renewed")
            #expect(afterFingerprint.host == "xmpp.example.com")
            #expect(afterFingerprint.port == 5223)
            #expect(!afterFingerprint.requireTLS)
        }

        /// The columns an `AccountSettingChange` can write.
        struct SettingColumns: Equatable {
            var displayName: String?
            var host: String?
            var port: Int?
            var resource: String?
            var isEnabled: Bool
            var connectOnLaunch: Bool
            var requireTLS: Bool

            init(_ account: Account) {
                self.displayName = account.displayName
                self.host = account.host
                self.port = account.port
                self.resource = account.resource
                self.isEnabled = account.isEnabled
                self.connectOnLaunch = account.connectOnLaunch
                self.requireTLS = account.requireTLS
            }

            func applying(_ change: AccountSettingChange) -> SettingColumns {
                var changed = self
                switch change {
                case let .displayName(displayName):
                    changed.displayName = displayName
                case let .endpoint(host, port):
                    changed.host = host
                    changed.port = port
                case let .resource(resource):
                    changed.resource = resource
                case let .isEnabled(isEnabled):
                    changed.isEnabled = isEnabled
                case let .connectOnLaunch(connectOnLaunch):
                    changed.connectOnLaunch = connectOnLaunch
                case let .requireTLS(requireTLS):
                    changed.requireTLS = requireTLS
                }
                return changed
            }
        }

        @Test(arguments: [
            AccountSettingChange.displayName("Alice"), .endpoint(host: "other.example.com", port: 5280), .resource("laptop"),
            .isEnabled(false), .connectOnLaunch(false), .requireTLS(false)
        ])
        func `A setting write changes only its own columns`(change: AccountSettingChange) async throws {
            let store = try outer.makeStore()
            var account = outer.makeAccount(connectOnLaunch: true)
            account.displayName = "Stored"
            account.host = "xmpp.example.com"
            account.port = 5223
            account.resource = "desktop"
            try await store.saveAccount(account)
            let before = try #require(try await store.fetchAccounts().first)

            try await store.updateAccountSetting(change, accountID: account.id)

            let after = try #require(try await store.fetchAccounts().first)
            #expect(SettingColumns(after) == SettingColumns(before).applying(change))
            #expect(SettingColumns(after) != SettingColumns(before))
        }

        enum AccountFieldWriter: String, CaseIterable, Sendable {
            case signInMethod, allowsPLAIN, accountSetting, certificateFingerprint

            func write(to store: SwiftDataPersistenceStore, accountID: UUID) async throws {
                switch self {
                case .signInMethod:
                    try await store.setSignInMethod(.browser, accountID: accountID)
                case .allowsPLAIN:
                    try await store.setAllowsPLAIN(true, accountID: accountID)
                case .accountSetting:
                    try await store.updateAccountSetting(.requireTLS(false), accountID: accountID)
                case .certificateFingerprint:
                    try await store.setCertificateFingerprint("fingerprint", accountID: accountID)
                }
            }

            func isWritten(in account: Account) -> Bool {
                switch self {
                case .signInMethod:
                    account.signInMethod == .browser
                case .allowsPLAIN:
                    account.allowsPLAIN
                case .accountSetting:
                    !account.requireTLS
                case .certificateFingerprint:
                    account.certificateFingerprint == "fingerprint"
                }
            }
        }

        @Test(arguments: AccountFieldWriter.allCases)
        func `An account field writer throws for a missing account`(writer: AccountFieldWriter) async throws {
            let store = try outer.makeStore()
            let id = UUID()

            let error = await #expect(throws: AccountService.AccountServiceError.self) {
                try await writer.write(to: store, accountID: id)
            }

            guard case .accountNotFound(id) = error else {
                Issue.record("Expected accountNotFound, got \(String(describing: error))")
                return
            }
        }

        @Test(arguments: AccountFieldWriter.allCases)
        func `An account field writer rolls back a failed save`(writer: AccountFieldWriter) async throws {
            try await withTemporaryDirectory { directory in
                let account = outer.makeAccount()
                try await SwiftDataPersistenceStore(modelContainer: ModelContainerFactory.makeContainer(at: directory)).saveAccount(account)
                let store = try outer.readOnlyStore(at: directory)

                await #expect(throws: (any Error).self) { try await writer.write(to: store, accountID: account.id) }

                // The same context's fetch returns its unsaved changes, so it reads what the next save would write.
                let unsaved = try #require(try await store.fetchAccounts().first)
                #expect(!writer.isWritten(in: unsaved))
                let reopened = try SwiftDataPersistenceStore(modelContainer: ModelContainerFactory.makeContainer(at: directory))
                var renamed = account
                renamed.displayName = "Renamed"
                try await reopened.saveAccount(renamed)
                let saved = try #require(try await reopened.fetchAccounts().first)
                #expect(!writer.isWritten(in: saved))
                #expect(saved.displayName == "Renamed")
            }
        }

        @Test
        func `Channel search limits are kept with the account until it is deleted`() async throws {
            let store = try outer.makeStore()
            var account = outer.makeAccount()
            try await store.saveAccount(account)
            let limits = ["search.example.com": ChannelSearchLimit(notBefore: Date(timeIntervalSince1970: 1000), consecutiveCount: 2)]

            try await store.updateChannelSearchLimits(accountID: account.id) { $0 = limits }
            account.displayName = "Alice"
            try await store.saveAccount(account)
            #expect(try await store.fetchChannelSearchLimits(accountID: account.id) == limits)

            try await store.deleteAccount(account.id)
            try await store.saveAccount(account)
            #expect(try await store.fetchChannelSearchLimits(accountID: account.id).isEmpty)
        }

        private func expectInsertedAccount(_ inserted: Account, matches account: Account) {
            #expect(inserted.id == account.id)
            #expect(inserted.jid == account.jid)
            #expect(inserted.createdAt == account.createdAt)
            #expect(inserted.displayName == account.displayName)
            #expect(inserted.isEnabled == false)
            #expect(inserted.connectOnLaunch == true)
            #expect(inserted.host == account.host)
            #expect(inserted.port == account.port)
            #expect(inserted.resource == account.resource)
            #expect(inserted.requireTLS == false)
            #expect(inserted.rosterVersion == account.rosterVersion)
            #expect(inserted.certificateFingerprint == "AA:BB")
            #expect(inserted.allowsPLAIN)
            #expect(inserted.importedFrom == "Adium")
        }

        @Test
        func `Save and fetch account`() async throws {
            let store = try outer.makeStore()
            let account = outer.makeAccount()

            try await store.saveAccount(account)
            let fetched = try await store.fetchAccounts()

            #expect(fetched.count == 1)
            #expect(fetched.first?.id == account.id)
            #expect(fetched.first?.jid == account.jid)
        }

        @Test
        func `Update existing account`() async throws {
            let store = try outer.makeStore()
            var account = outer.makeAccount()
            try await store.saveAccount(account)

            account.displayName = "Updated"
            account.connectOnLaunch = true
            try await store.saveAccount(account)

            let fetched = try await store.fetchAccounts()
            #expect(fetched.count == 1)
            #expect(fetched.first?.displayName == "Updated")
            #expect(fetched.first?.connectOnLaunch == true)
        }

        @Test
        func `Delete account`() async throws {
            let store = try outer.makeStore()
            let account = outer.makeAccount()
            try await store.saveAccount(account)

            try await store.deleteAccount(account.id)
            let fetched = try await store.fetchAccounts()
            #expect(fetched.isEmpty)
        }

        @Test
        func `Delete account nullifies relationships`() async throws {
            let store = try outer.makeStore()
            let account = outer.makeAccount()
            try await store.saveAccount(account)

            let contact = outer.makeContact(accountID: account.id)
            try await store.upsertContact(contact)

            let conversation = outer.makeConversation(accountID: account.id)
            try await store.upsertConversation(conversation)

            try await store.deleteAccount(account.id)

            // Records no longer associated with the deleted account
            let contacts = try await store.fetchContacts(for: account.id)
            let conversations = try await store.fetchConversations(for: account.id)
            #expect(contacts.isEmpty)
            #expect(conversations.isEmpty)

            // But conversation record still exists (nullified, not cascade-deleted)
            let allConversations = try await store.fetchAllConversations()
            #expect(allConversations.count == 1)
            #expect(allConversations.first?.accountID == nil)
        }
    }
}

/// The account record's attributes as they stood before accounts had an order of their own.
private enum PositionlessSchema {
    @Model
    final class AccountRecord {
        @Attribute(.unique) var id: UUID
        var jid: String
        var displayName: String?
        var isEnabled = true
        var connectOnLaunch = false
        var host: String?
        var port: Int?
        var resource: String?
        var requireTLS = true
        var rosterVersion: String?
        var certificateFingerprint: String?
        var allowsPLAIN = false
        var signInMethod = "password"
        var channelSearchLimits: Data?
        var importedFrom: String?
        var createdAt: Date

        init(id: UUID, jid: String, createdAt: Date) {
            self.id = id
            self.jid = jid
            self.createdAt = createdAt
        }
    }
}
