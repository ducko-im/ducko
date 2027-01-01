import DuckoCore
import DuckoTestSupport
import DuckoXMPP
import Foundation
import Testing

/// An account connected with a roster, and the server's side of the connection.
@MainActor
final class RosterUIFixture {
    let transport: MockTransport
    let environment: AppEnvironment
    let accountID: UUID
    let server: MockServerSession

    private init(server: MockServerSession, environment: AppEnvironment, accountID: UUID) {
        self.transport = server.transport
        self.server = server
        self.environment = environment
        self.accountID = accountID
    }

    /// Connects with a roster holding `item`, Bob, and gives him the private alias `alias` when one is passed.
    static func connected(item: String = "<item jid='bob@example.com'/>", alias: String? = nil) async throws -> RosterUIFixture {
        let transport = MockTransport()
        let store = MockPersistenceStore()
        let environment = AppEnvironment(
            store: store, transcripts: MockTranscriptStore(), credentialStore: NullCredentialStore(),
            clientFactory: MockXMPPClientFactory(transport: transport, modules: [RosterModule()])
        )
        let id = try await environment.accountService.createAccount(jidString: "alice@example.com")
        let server = MockServerSession(transport: transport)
        try await server.connect(environment, accountID: id) { server in
            let initial = try await server.next("jabber:iq:roster")
            await server.reply(to: initial, contents: "<query xmlns='jabber:iq:roster'>\(item)</query>")
        }
        try await eventually { environment.rosterService.contact(jidString: "bob@example.com", accountID: id) != nil }
        if let alias, let bob = environment.rosterService.contact(jidString: "bob@example.com", accountID: id) {
            try await store.updateContactIfExists(bob.id, accountID: id, update: .alias(alias))
            try await environment.rosterService.loadContacts(for: id)
        }
        await transport.clearSentBytes()
        return RosterUIFixture(server: server, environment: environment, accountID: id)
    }

    var bob: Contact? {
        environment.rosterService.contact(jidString: "bob@example.com", accountID: accountID)
    }

    /// Acknowledges the next roster set and answers its read-back with a roster holding `item`. Returns the set.
    func completeMutation(readingBack item: String) async throws -> String {
        let mutation = try await server.next("type=\"set\"")
        await server.reply(to: mutation)
        let readback = try await server.next("type=\"get\"")
        await server.reply(to: readback, contents: "<query xmlns='jabber:iq:roster'>\(item)</query>")
        return mutation
    }

    func sentRosterSets() async -> [String] {
        await transport.sentBytes.map { String(decoding: $0, as: UTF8.self) }
            .filter { $0.contains("jabber:iq:roster") && $0.contains("type=\"set\"") }
    }

    /// Acknowledges the removal, then removes the contact by push while its readback is still pending, so the
    /// confirmed removal ends with an incomplete outcome.
    func completeRemovalWithFailedReadback() async throws {
        let mutation = try await server.next("type=\"set\"")
        await server.reply(to: mutation)
        let readback = try await server.next("type=\"get\"")
        await transport.simulateReceive("<iq type='set' id='removed'><query xmlns='jabber:iq:roster'><item jid='bob@example.com' subscription='remove'/></query></iq>")
        try await eventually { self.environment.rosterService.contact(jidString: "bob@example.com", accountID: self.accountID) == nil }
        await server.reply(to: readback)
    }

    func tearDown() async {
        await environment.accountService.disconnect(accountID: accountID)
        await environment.shutdown(within: .seconds(2))
    }
}
