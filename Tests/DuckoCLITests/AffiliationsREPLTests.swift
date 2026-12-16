import DuckoCore
import DuckoTestSupport
import DuckoXMPP
import Foundation
import Testing
@testable import DuckoCLI

private let roomJID = "r@rooms.example.com"

/// `/affiliations` lists one affiliation, or everyone with an affiliation grouped by rank.
@MainActor
struct AffiliationsREPLTests {
    /// A REPL session for `alice@example.com` that is not connected, so every list query fails.
    private static func offlineContext(formatter: any CLIFormatter) async throws -> REPLContext {
        let environment = AppEnvironment(store: MockPersistenceStore(), transcripts: MockTranscriptStore(), credentialStore: NullCredentialStore())
        let accountID = try await environment.accountService.createAccount(jidString: "alice@example.com", host: "example.com", port: 5222)
        return try REPLContext(formatter: formatter, environment: environment, accountID: accountID, accountJID: #require(BareJID.parse("alice@example.com")))
    }

    @Test(arguments: [PlainFormatter() as any CLIFormatter, ANSIFormatter()])
    func `everyone with an affiliation is grouped by rank, owners first and banned last`(formatter: any CLIFormatter) {
        let items = [
            RoomAffiliationItem(jidString: "dave@example.com", affiliation: .member),
            RoomAffiliationItem(jidString: "eve@example.com", affiliation: .outcast),
            RoomAffiliationItem(jidString: "alice@example.com", affiliation: .owner, nickname: "alice"),
            RoomAffiliationItem(jidString: "frank@example.com", affiliation: .member),
            RoomAffiliationItem(jidString: "bob@example.com", affiliation: .admin)
        ]

        let lines = affiliationListLines(items, empty: .allAffiliations(room: roomJID), formatter: formatter)

        #expect(lines == [
            "--- Owners (1) ---", "  alice@example.com (alice)",
            "--- Admins (1) ---", "  bob@example.com",
            "--- Members (2) ---", "  dave@example.com", "  frank@example.com",
            "--- Banned (1) ---", "  eve@example.com"
        ])
    }

    @Test func `a room where no one has an affiliation prints one empty result`() {
        let lines = affiliationListLines([], empty: .allAffiliations(room: roomJID), formatter: PlainFormatter())

        #expect(lines == ["No affiliations."])
    }

    @Test func `a failing list query prints only the error`() async throws {
        let context = try await Self.offlineContext(formatter: JSONFormatter())

        let lines = await affiliationsREPLLines("", roomJID: roomJID, context: context)

        let line = try #require(lines.first)
        #expect(lines.count == 1)
        let record = try JSONDecoder().decode([String: String].self, from: Data(line.utf8))
        #expect(record["type"] == "error")
    }

    @Test func `lists the room refuses as forbidden are left out and named after the rest`() async throws {
        let session = try await ConnectedRoomSession.connect(
            formatter: PlainFormatter(),
            lists: ["owner": ["alice@example.com"], "admin": ["bob@example.com"], "member": ["dave@example.com"]],
            refusing: ["owner": "forbidden"]
        )

        let lines = await affiliationsREPLLines("", roomJID: roomJID, context: session.context)

        #expect(lines == [
            "--- Admins (1) ---", "  bob@example.com",
            "--- Members (1) ---", "  dave@example.com",
            "The room doesn't let you see: Owners"
        ])
        await session.disconnect()
    }

    @Test func `under json the refused lists are one structured record`() async throws {
        let session = try await ConnectedRoomSession.connect(
            formatter: JSONFormatter(), lists: ["member": ["dave@example.com"]], refusing: ["outcast": "forbidden", "owner": "forbidden"]
        )

        let lines = await affiliationsREPLLines("", roomJID: roomJID, context: session.context)

        let note = try #require(lines.last)
        expectSnakeCaseKeys(note)
        let record = try #require(JSONSerialization.jsonObject(with: Data(note.utf8)) as? [String: Any])
        #expect(record["type"] as? String == "affiliations_refused")
        #expect(record["room"] as? String == roomJID)
        #expect(record["affiliations"] as? [String] == ["owner", "outcast"])
        await session.disconnect()
    }

    private static let everyListRefused = ["owner": "forbidden", "admin": "forbidden", "member": "forbidden", "outcast": "forbidden"]

    @Test func `a room that refuses every list prints only the refusal`() async throws {
        let session = try await ConnectedRoomSession.connect(formatter: PlainFormatter(), lists: [:], refusing: Self.everyListRefused)

        let lines = await affiliationsREPLLines("", roomJID: roomJID, context: session.context)

        #expect(lines == ["The room doesn't let you see: Owners, Admins, Members, Banned"])
        await session.disconnect()
    }

    @Test func `under json a room that refuses every list prints only the refused record`() async throws {
        let session = try await ConnectedRoomSession.connect(formatter: JSONFormatter(), lists: [:], refusing: Self.everyListRefused)

        let lines = await affiliationsREPLLines("", roomJID: roomJID, context: session.context)

        let line = try #require(lines.first)
        #expect(lines.count == 1)
        let record = try #require(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        #expect(record["type"] as? String == "affiliations_refused")
        #expect(record["affiliations"] as? [String] == ["owner", "admin", "member", "outcast"])
        await session.disconnect()
    }

    @Test func `empty readable lists still print the empty result before the refusal`() async throws {
        let session = try await ConnectedRoomSession.connect(
            formatter: PlainFormatter(), lists: [:], refusing: ["owner": "forbidden", "admin": "forbidden", "outcast": "forbidden"]
        )

        let lines = await affiliationsREPLLines("", roomJID: roomJID, context: session.context)

        #expect(lines == ["No affiliations.", "The room doesn't let you see: Owners, Admins, Banned"])
        await session.disconnect()
    }

    @Test func `a list refused for any other reason prints only the error`() async throws {
        let session = try await ConnectedRoomSession.connect(
            formatter: PlainFormatter(), lists: ["member": ["dave@example.com"]], refusing: ["owner": "not-allowed"]
        )

        let lines = await affiliationsREPLLines("", roomJID: roomJID, context: session.context)

        #expect(lines == [session.context.formatter.formatError(XMPPStanzaError(errorType: .cancel, condition: .notAllowed))])
        await session.disconnect()
    }

    @Test(arguments: [("banned", "outcast"), ("outcast", "outcast"), ("member", "member")])
    func `one affiliation is asked of the server, with banned for outcasts`(argument: String, affiliation: String) async throws {
        let session = try await ConnectedRoomSession.connect(formatter: PlainFormatter(), lists: [affiliation: ["eve@example.com"]])

        let lines = await affiliationsREPLLines(argument, roomJID: roomJID, context: session.context)

        #expect(await session.queriedAffiliations() == [affiliation])
        let name = try affiliationListName(#require(RoomAffiliation(rawValue: affiliation)))
        #expect(lines == ["--- \(name) (1) ---", "  eve@example.com"])
        await session.disconnect()
    }

    @Test(arguments: ["none", "remove", "moderator"])
    func `a word that names no listed affiliation prints the usage`(argument: String) async throws {
        let context = try await Self.offlineContext(formatter: PlainFormatter())

        let lines = await affiliationsREPLLines(argument, roomJID: roomJID, context: context)

        #expect(lines == ["Usage: /affiliations [member|admin|owner|banned]"])
    }
}

/// A REPL session for `alice@example.com`, connected to a room that answers each affiliation list query from `lists`
/// and refuses each list in `refusing` with the stanza error condition given.
@MainActor
private struct ConnectedRoomSession {
    let context: REPLContext
    let transport: MockTransport
    let connection: Task<Void, any Error>

    static func connect(
        formatter: any CLIFormatter, lists: [String: [String]], refusing refused: [String: String] = [:]
    ) async throws -> ConnectedRoomSession {
        let transport = MockTransport()
        await transport.autoReply { stanza in affiliationListReply(to: stanza, from: roomJID, lists: lists, refusing: refused) }
        let environment = AppEnvironment(
            store: MockPersistenceStore(), transcripts: MockTranscriptStore(), credentialStore: NullCredentialStore(),
            clientFactory: MockXMPPClientFactory(transport: transport, modules: [MUCModule()])
        )
        let accountService = environment.accountService
        let accountID = try await accountService.createAccount(jidString: "alice@example.com", host: "example.com", port: 5222)
        let connection = Task { @MainActor in try await accountService.connect(accountID: accountID, password: "secret") }
        await simulateNoTLSConnect(transport)
        for _ in 0 ..< 100 where accountService.connectedClient(for: accountID) == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(accountService.connectedClient(for: accountID) != nil)
        let context = try REPLContext(
            formatter: formatter, environment: environment, accountID: accountID, accountJID: #require(BareJID.parse("alice@example.com"))
        )
        return ConnectedRoomSession(context: context, transport: transport, connection: connection)
    }

    func disconnect() async {
        await context.environment.accountService.disconnect(accountID: context.accountID)
        _ = await connection.result
    }

    /// The affiliations of the list queries sent, in the order sent.
    func queriedAffiliations() async -> [String] {
        await transport.sentBytes.compactMap { bytes in
            let stanza = String(decoding: bytes, as: UTF8.self)
            return stanza.contains("muc#admin") ? quotedValue(after: "affiliation=\"", in: stanza) : nil
        }
    }
}
