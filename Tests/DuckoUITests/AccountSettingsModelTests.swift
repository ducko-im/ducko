import DuckoCore
import DuckoTestSupport
import DuckoXMPP
import Foundation
import Testing
@testable import DuckoUI

private struct SettingWriteError: Error {}

@MainActor
struct AccountSettingsModelTests {
    private let store = MockPersistenceStore()
    private let model = AccountSettingsModel()
    private let alice = Account(
        id: UUID(), jid: BareJID.parse("alice@example.com")!, displayName: "Alice", isEnabled: true, connectOnLaunch: false,
        createdAt: Date()
    )
    private let bob = Account(id: UUID(), jid: BareJID.parse("bob@example.com")!, isEnabled: true, connectOnLaunch: false, createdAt: Date())

    private func makeLoadedService() async throws -> AccountService {
        await store.addAccount(alice)
        await store.addAccount(bob)
        let service = AccountService(store: store, credentialStore: NullCredentialStore())
        try await service.loadAccounts()
        return service
    }

    private func storedAlice() async throws -> Account {
        try #require(try await store.fetchAccounts().first { $0.id == alice.id })
    }

    // MARK: - Errors

    @Test func `a failed save is kept for its account until that account's next save succeeds`() async throws {
        let service = try await makeLoadedService()

        await store.setAccountSettingWriteError(SettingWriteError())
        #expect(await !model.apply(.requireTLS(false), to: alice.id, in: service))
        #expect(model.errors[alice.id] != nil)

        await store.setAccountSettingWriteError(nil)
        #expect(await model.apply(.requireTLS(false), to: bob.id, in: service))
        #expect(model.errors[alice.id] != nil)
        #expect(model.errors[bob.id] == nil)

        #expect(await model.apply(.requireTLS(false), to: alice.id, in: service))
        #expect(model.errors[alice.id] == nil)
    }

    // MARK: - Text fields

    @Test func `Return followed by leaving the field saves once`() async throws {
        let service = try await makeLoadedService()
        let draft = AccountFieldDraft("Alice")
        draft.text = "Bob"

        await model.commitDisplayName(draft, for: alice.id, in: service)
        await model.commitDisplayName(draft, for: alice.id, in: service)

        #expect(await store.accountSettingWriteCount == 1)
        #expect(try await storedAlice().displayName == "Bob")
    }

    @Test func `typing the stored name back before the first save reloads still saves it`() async throws {
        let service = try await makeLoadedService()
        let draft = AccountFieldDraft("Alice")
        let reloadEntered = AsyncSemaphore()
        let reloadRelease = AsyncSemaphore()
        await store.installFetchAccountsGate(entered: reloadEntered, release: reloadRelease)

        draft.text = "Bob"
        let first = Task { await model.commitDisplayName(draft, for: alice.id, in: service) }
        await reloadEntered.wait()
        draft.text = "Alice"
        await model.commitDisplayName(draft, for: alice.id, in: service)
        await reloadRelease.signal()
        await first.value

        #expect(await store.accountSettingWriteCount == 2)
        #expect(try await storedAlice().displayName == "Alice")
    }

    @Test func `a failed save shows the stored name again`() async throws {
        let service = try await makeLoadedService()
        let draft = AccountFieldDraft("Alice")
        await store.setAccountSettingWriteError(SettingWriteError())

        draft.text = "Bob"
        await model.commitDisplayName(draft, for: alice.id, in: service)

        #expect(draft.text == "Alice")
        #expect(draft.lastCommitted == "Alice")
        #expect(model.errors[alice.id] != nil)
    }

    @Test func `clearing the display name stores none`() async throws {
        let service = try await makeLoadedService()
        let draft = AccountFieldDraft("Alice")

        draft.text = "  "
        await model.commitDisplayName(draft, for: alice.id, in: service)

        #expect(await store.accountSettingWriteCount == 1)
        #expect(try await storedAlice().displayName == nil)
    }

    @Test func `the resource field saves its text, and clearing it stores none`() async throws {
        let service = try await makeLoadedService()
        let draft = AccountFieldDraft("")

        draft.text = "laptop"
        await model.commitResource(draft, for: alice.id, in: service)
        #expect(try await storedAlice().resource == "laptop")

        draft.text = ""
        await model.commitResource(draft, for: alice.id, in: service)
        #expect(try await storedAlice().resource == nil)
    }

    @Test func `a failed resource save shows the stored resource again`() async throws {
        let service = try await makeLoadedService()
        try await service.applySetting(.resource("laptop"), to: alice.id)
        let draft = AccountFieldDraft("laptop")
        await store.setAccountSettingWriteError(SettingWriteError())

        draft.text = "desktop"
        await model.commitResource(draft, for: alice.id, in: service)

        #expect(draft.text == "laptop")
        #expect(draft.lastCommitted == "laptop")
        #expect(model.errors[alice.id] != nil)
    }

    // MARK: - Server and port

    @Test func `a server without a port is saved with the default port`() async throws {
        let service = try await makeLoadedService()
        let host = AccountFieldDraft("")
        let port = AccountFieldDraft("")

        host.text = "xmpp.example.com"
        await model.commitEndpoint(host: host, port: port, for: alice.id, in: service)

        let stored = try await storedAlice()
        #expect(stored.host == "xmpp.example.com")
        #expect(stored.port == 5222)
        #expect(port.text == "5222")
    }

    @Test func `clearing the server clears the port too`() async throws {
        let service = try await makeLoadedService()
        try await service.applySetting(.endpoint(host: "xmpp.example.com", port: 5223), to: alice.id)
        let host = AccountFieldDraft("xmpp.example.com")
        let port = AccountFieldDraft("5223")

        host.text = ""
        await model.commitEndpoint(host: host, port: port, for: alice.id, in: service)

        let stored = try await storedAlice()
        #expect(stored.host == nil)
        #expect(stored.port == nil)
        #expect(port.text.isEmpty)
    }

    @Test func `a failed server save shows the stored server and port again`() async throws {
        let service = try await makeLoadedService()
        try await service.applySetting(.endpoint(host: "xmpp.example.com", port: 5223), to: alice.id)
        let host = AccountFieldDraft("xmpp.example.com")
        let port = AccountFieldDraft("5223")
        await store.setAccountSettingWriteError(SettingWriteError())

        host.text = "other.example.com"
        port.text = "5300"
        await model.commitEndpoint(host: host, port: port, for: alice.id, in: service)

        #expect(host.text == "xmpp.example.com")
        #expect(host.lastCommitted == "xmpp.example.com")
        #expect(port.text == "5223")
        #expect(port.lastCommitted == "5223")
        #expect(model.errors[alice.id] != nil)
    }

    @Test(arguments: [("", "5223"), ("xmpp.example.com", "70000")])
    func `a port without a server or out of range is not saved`(hostText: String, portText: String) async throws {
        let service = try await makeLoadedService()
        let host = AccountFieldDraft("")
        let port = AccountFieldDraft("")

        host.text = hostText
        port.text = portText
        await model.commitEndpoint(host: host, port: port, for: alice.id, in: service)

        #expect(await store.accountSettingWriteCount == 0)
    }
}
