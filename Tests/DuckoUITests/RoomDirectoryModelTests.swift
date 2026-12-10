import DuckoCore
import DuckoTestSupport
import DuckoXMPP
import Foundation
import Testing
@testable import DuckoUI

@MainActor
struct RoomDirectoryModelTests {
    private static let rooms = [
        (jid: "pond@conference.example.com", name: "Pond Club"),
        (jid: "book@conference.example.com", name: "Book Club"),
        (jid: "picnic@conference.example.com", name: "Saturday Picnic")
    ]

    @Test func `typing filters the loaded rooms by name or address`() async throws {
        let fixture = try await RoomDirectoryFixture.connected()
        try await fixture.loadRooms(Self.rooms)
        let model = fixture.model

        #expect(model.entries.map(\.jidString) == Self.rooms.map(\.jid))
        model.query = "club"
        #expect(model.entries.map(\.jidString) == ["pond@conference.example.com", "book@conference.example.com"])
        model.query = "PICNIC@"
        #expect(model.entries.map(\.jidString) == ["picnic@conference.example.com"])
        model.query = "ducks"
        #expect(model.entries.isEmpty)
        #expect(model.browseStatus?.text == "Press Return to search the room directory.")
        #expect(model.searchStatus == nil)
        await fixture.tearDown()
    }

    @Test func `editing the query after a search returns to filtering the loaded rooms`() async throws {
        let fixture = try await RoomDirectoryFixture.connected()
        try await fixture.loadRooms(Self.rooms)
        let model = fixture.model

        model.query = "swift"
        model.submitSearch(environment: fixture.environment)
        #expect(model.searchStatus?.text == "Searching…")
        #expect(model.entries.isEmpty)
        let search = try await fixture.searchRequest(for: "swift")
        await fixture.answerSearch(search, rooms: ["swift@conference.example.com"])
        try await eventually { model.searchStatus?.text == "1 room" }
        #expect(model.entries.map(\.jidString) == ["swift@conference.example.com"])

        model.query = "club"
        #expect(model.searchStatus == nil)
        #expect(model.entries.map(\.jidString) == ["pond@conference.example.com", "book@conference.example.com"])
        await fixture.tearDown()
    }

    @Test func `a room list answered after a search leaves the search results listed`() async throws {
        let fixture = try await RoomDirectoryFixture.connected()
        let model = fixture.model
        let selection = Task { await model.selectAccount(fixture.accountID, environment: fixture.environment) }
        let roomList = try await fixture.roomListRequest()

        model.query = "swift"
        model.submitSearch(environment: fixture.environment)
        let search = try await fixture.searchRequest(for: "swift")
        await fixture.answerSearch(search, rooms: ["swift@conference.example.com"])
        try await eventually { model.searchStatus?.text == "1 room" }
        await fixture.answerRoomList(roomList, rooms: Self.rooms)
        await selection.value

        #expect(model.loadedRooms.map(\.jidString) == Self.rooms.map(\.jid))
        #expect(model.entries.map(\.jidString) == ["swift@conference.example.com"])
        #expect(model.searchStatus?.text == "1 room")
        await fixture.tearDown()
    }

    @Test func `a search answered after the edited query's search started changes neither the status nor the cursor`() async throws {
        let fixture = try await RoomDirectoryFixture.connected()
        try await fixture.loadRooms([])
        let model = fixture.model

        model.query = "alpha"
        model.submitSearch(environment: fixture.environment)
        let alpha = try await fixture.searchRequest(for: "alpha")
        model.query = "beta"
        #expect(model.searchStatus == nil)
        model.submitSearch(environment: fixture.environment)
        let beta = try await fixture.searchRequest(for: "beta")

        await fixture.answerSearch(alpha, rooms: ["alpha@conference.example.com"], last: "alpha-cursor")
        try await Task.sleep(for: .milliseconds(200))
        #expect(model.searchStatus?.text == "Searching…")
        #expect(model.entries.isEmpty)

        await fixture.answerSearch(beta, rooms: ["beta@conference.example.com"], last: "beta-cursor")
        try await eventually { model.searchStatus?.text == "1 room" }
        #expect(model.entries.map(\.jidString) == ["beta@conference.example.com"])

        model.loadMore(environment: fixture.environment)
        let page = try await fixture.searchRequest(for: "beta")
        #expect(page.contains("<after>beta-cursor</after>"))
        await fixture.tearDown()
    }

    @Test func `a room list answered after a switch away and back is neither listed nor ends the current load`() async throws {
        let fixture = try await RoomDirectoryFixture.connected()
        let model = fixture.model
        let first = Task { await model.selectAccount(fixture.accountID, environment: fixture.environment) }
        let stale = try await fixture.roomListRequest()
        await model.selectAccount(nil, environment: fixture.environment)
        let second = Task { await model.selectAccount(fixture.accountID, environment: fixture.environment) }
        let current = try await fixture.roomListRequest()

        await fixture.answerRoomList(stale, rooms: Self.rooms)
        await first.value
        #expect(model.loadedRooms.isEmpty)
        #expect(model.isBrowsing)

        await fixture.answerRoomList(current, rooms: [Self.rooms[2]])
        await second.value
        #expect(model.loadedRooms.map(\.jidString) == ["picnic@conference.example.com"])
        #expect(!model.isBrowsing)
        await fixture.tearDown()
    }

    @Test func `a first page the rate limit held back lists the loaded rooms during the wait`() async throws {
        let fixture = try await RoomDirectoryFixture.connected()
        try await fixture.loadRooms(Self.rooms)
        let model = fixture.model

        model.query = "club"
        model.submitSearch(environment: fixture.environment)
        let search = try await fixture.searchRequest(for: "club")
        await fixture.answerSearchError(search, RoomDirectoryFixture.rateLimitError)
        try await eventually { !model.isSearching }

        #expect(model.directoryResults == nil)
        #expect(model.searchStatus == nil)
        #expect(model.remainingCooldownSeconds != nil)
        #expect(model.entries.map(\.jidString) == ["pond@conference.example.com", "book@conference.example.com"])
        await fixture.tearDown()
    }

    @Test func `the next page joins the results listed so far`() async throws {
        let fixture = try await RoomDirectoryFixture.connected()
        try await fixture.loadRooms([])
        let model = fixture.model

        model.query = "swift"
        model.submitSearch(environment: fixture.environment)
        let first = try await fixture.searchRequest(for: "swift")
        await fixture.answerSearch(first, rooms: ["swift@conference.example.com"], last: "page-1")
        try await eventually { model.searchStatus?.text == "1 room" }
        #expect(model.hasMoreResults)

        model.loadMore(environment: fixture.environment)
        let next = try await fixture.searchRequest(for: "swift")
        #expect(next.contains("<after>page-1</after>"))
        await fixture.answerSearch(next, rooms: ["swiftui@conference.example.com"])
        try await eventually { !model.isSearching }

        #expect(model.entries.map(\.jidString) == ["swift@conference.example.com", "swiftui@conference.example.com"])
        #expect(model.searchStatus?.text == "2 rooms")
        await fixture.tearDown()
    }

    @Test func `a page that loads after a failed one leaves no error`() async throws {
        let fixture = try await RoomDirectoryFixture.connected()
        try await fixture.loadRooms([])
        let model = fixture.model

        model.query = "swift"
        model.submitSearch(environment: fixture.environment)
        let first = try await fixture.searchRequest(for: "swift")
        await fixture.answerSearch(first, rooms: ["swift@conference.example.com"], last: "page-1")
        try await eventually { model.searchStatus?.text == "1 room" }

        model.loadMore(environment: fixture.environment)
        let failed = try await fixture.searchRequest(for: "swift")
        await fixture.answerSearchError(failed, RoomDirectoryFixture.serverError)
        try await eventually { !model.isSearching }
        #expect(model.searchStatus?.isError == true)

        model.loadMore(environment: fixture.environment)
        let retried = try await fixture.searchRequest(for: "swift")
        #expect(retried.contains("<after>page-1</after>"))
        await fixture.answerSearch(retried, rooms: ["swiftui@conference.example.com"])
        try await eventually { !model.isSearching }

        #expect(model.searchError == nil)
        #expect(model.searchStatus?.text == "2 rooms")
        await fixture.tearDown()
    }
}

/// An account connected over a `MockTransport` whose server lists `conference.example.com` as its room service and
/// `search.example.com` as its room directory. Room list and search requests wait for the test to answer them.
@MainActor
private final class RoomDirectoryFixture {
    let transport: MockTransport
    let environment: AppEnvironment
    let accountID: UUID
    let model = RoomDirectoryModel()
    private var handedOut: Set<String> = []

    private init(transport: MockTransport, environment: AppEnvironment, accountID: UUID) {
        self.transport = transport
        self.environment = environment
        self.accountID = accountID
    }

    static func connected() async throws -> RoomDirectoryFixture {
        let transport = MockTransport()
        await transport.autoReply(Self.answerDiscovery)
        let environment = AppEnvironment(
            store: MockPersistenceStore(), transcripts: MockTranscriptStore(), credentialStore: NullCredentialStore(),
            clientFactory: MockXMPPClientFactory(transport: transport, modules: [ServiceDiscoveryModule(), MUCModule(), ChannelSearchModule()])
        )
        let id = try await environment.accountService.createAccount(jidString: "alice@example.com")
        try await MockServerSession(transport: transport).connect(environment, accountID: id)
        return RoomDirectoryFixture(transport: transport, environment: environment, accountID: id)
    }

    /// Chooses the account and answers its room list with `rooms`.
    func loadRooms(_ rooms: [(jid: String, name: String)]) async throws {
        let selection = Task { await model.selectAccount(accountID, environment: environment) }
        let request = try await roomListRequest()
        await answerRoomList(request, rooms: rooms)
        await selection.value
    }

    func roomListRequest() async throws -> String {
        try await next { $0.contains(XMPPNamespaces.discoItems) && $0.contains("to=\"conference.example.com\"") }
    }

    func searchRequest(for keyword: String) async throws -> String {
        try await next { $0.contains("<search") && $0.contains("<value>\(keyword)</value>") }
    }

    func answerRoomList(_ request: String, rooms: [(jid: String, name: String)]) async {
        let items = rooms.map { "<item jid=\"\($0.jid)\" name=\"\($0.name)\"/>" }.joined()
        await answer(request, from: "conference.example.com", with: "<query xmlns=\"\(XMPPNamespaces.discoItems)\">\(items)</query>")
    }

    func answerSearch(_ request: String, rooms: [String], last: String? = nil) async {
        let items = rooms.map { "<item address=\"\($0)\"/>" }.joined()
        let set = last.map { "<set xmlns=\"\(XMPPNamespaces.rsm)\"><last>\($0)</last></set>" } ?? ""
        await answer(request, from: "search.example.com", with: "<result xmlns=\"\(XMPPNamespaces.channelSearch)\">\(items)\(set)</result>")
    }

    /// A search refused with a server failure.
    static let serverError = "<error type=\"cancel\"><internal-server-error xmlns=\"urn:ietf:params:xml:ns:xmpp-stanzas\"/></error>"

    /// A search the directory rate-limits for 30 seconds.
    static let rateLimitError = """
    <error type="wait"><resource-constraint xmlns="urn:ietf:params:xml:ns:xmpp-stanzas"/>\
    <rate-limit xmlns="\(XMPPNamespaces.channelSearchError)" retry-after="30"/></error>
    """

    func answerSearchError(_ request: String, _ error: String) async {
        guard let id = extractIQID(from: request) else { Issue.record("Missing id"); return }
        await transport.simulateReceive("<iq type=\"error\" id=\"\(id)\" from=\"search.example.com\">\(error)</iq>")
    }

    func tearDown() async {
        await environment.accountService.disconnect(accountID: accountID)
        await environment.shutdown(within: .seconds(2))
    }

    /// The earliest sent stanza matching `predicate` whose IQ id this fixture has not handed out yet.
    private func next(_ predicate: @escaping @Sendable (String) -> Bool) async throws -> String {
        let seen = handedOut
        let stanza = try await awaitSent(on: transport) { predicate($0) && !seen.contains(extractIQID(from: $0) ?? "") }
        if let id = extractIQID(from: stanza) { handedOut.insert(id) }
        return stanza
    }

    private func answer(_ request: String, from entity: String, with payload: String) async {
        guard let id = extractIQID(from: request) else { Issue.record("Missing id"); return }
        await transport.simulateReceive("<iq type=\"result\" id=\"\(id)\" from=\"\(entity)\">\(payload)</iq>")
    }

    /// Answers the account's own disco#info, the server's items and the two services' disco#info.
    private nonisolated static func answerDiscovery(_ stanza: String) -> String? {
        guard let id = extractIQID(from: stanza) else { return nil }
        let info = XMPPNamespaces.discoInfo
        let reply: (String, String) -> String = { entity, payload in
            "<iq type=\"result\" id=\"\(id)\" from=\"\(entity)\">\(payload)</iq>"
        }
        if stanza.contains(XMPPNamespaces.discoItems), stanza.contains("to=\"example.com\"") {
            return reply("example.com", """
            <query xmlns="\(XMPPNamespaces.discoItems)"><item jid="conference.example.com"/><item jid="search.example.com"/></query>
            """)
        }
        guard stanza.contains(info) else { return nil }
        if stanza.contains("to=\"alice@example.com\"") {
            return reply("alice@example.com", "<query xmlns=\"\(info)\"/>")
        }
        if stanza.contains("to=\"conference.example.com\"") {
            return reply("conference.example.com", "<query xmlns=\"\(info)\"><identity category=\"conference\" type=\"text\"/></query>")
        }
        if stanza.contains("to=\"search.example.com\"") {
            return reply("search.example.com", "<query xmlns=\"\(info)\"><feature var=\"\(XMPPNamespaces.channelSearch)\"/></query>")
        }
        return nil
    }
}
