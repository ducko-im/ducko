import DuckoTestSupport
import Testing
@testable import DuckoXMPP

enum PresenceDecorationTests {
    /// Every way the client sends an available presence.
    enum PresenceSource: CaseIterable {
        case initial
        case broadcast
        case directed
        case roomJoin
        case nicknameChange

        func send(presenceModule: PresenceModule, mucModule: MUCModule) async throws {
            let room = try #require(BareJID.parse("room@conference.example.com"))
            switch self {
            case .initial:
                break
            case .broadcast:
                try await presenceModule.broadcastPresence(show: .away)
            case .directed:
                try await presenceModule.sendDirectedPresence(to: #require(JID.parse("contact@example.com")))
            case .roomJoin:
                _ = try await mucModule.joinRoom(room, nickname: "alice")
            case .nicknameChange:
                try await mucModule.changeNickname(in: room, to: "alicia")
            }
        }
    }

    /// Connects a client bound to `user@example.com/ducko` with `modules` registered.
    private static func connectedClient(registering modules: [any XMPPModule]) async throws -> (MockTransport, XMPPClient) {
        let mock = MockTransport()
        await mock.answerDiscoInfo(of: "room@conference.example.com")
        let client = XMPPClient(
            domain: "example.com",
            credentials: .init(username: "user", password: "pass"),
            transport: mock, requireTLS: false, allowsPLAIN: true
        )
        for module in modules {
            await client.register(module)
        }

        let connectTask = Task { try await client.connect(host: "example.com", port: 5222) }
        await simulateNoTLSConnect(mock)
        try await connectTask.value
        return (mock, client)
    }

    @Test
    static func `only a broadcast given an idle time carries one`() async throws {
        let presenceModule = PresenceModule()
        let (mock, client) = try await connectedClient(registering: [presenceModule])

        try await presenceModule.broadcastPresence(show: .away, idleSince: "2026-12-29T10:00:00Z")
        try await presenceModule.broadcastPresence()

        let sent = await mock.sentBytes.suffix(2).map { String(decoding: $0, as: UTF8.self) }
        #expect(sent.first?.contains("<idle xmlns=\"urn:xmpp:idle:1\" since=\"2026-12-29T10:00:00Z\"/>") == true)
        #expect(sent.last?.contains("<idle") == false)

        await disconnectFast(client)
    }

    @Test
    static func `the features list idle times only while they are announced`() {
        let presenceModule = PresenceModule()
        #expect(presenceModule.features.isEmpty)

        presenceModule.setAnnouncesIdleTime(true)
        #expect(presenceModule.features == [XMPPNamespaces.idle])

        presenceModule.setAnnouncesIdleTime(false)
        #expect(presenceModule.features.isEmpty)
    }

    @Test(arguments: PresenceSource.allCases)
    static func `an available presence carries both caps forms and the avatar update element`(source: PresenceSource) async throws {
        let capsModule = CapsModule()
        let presenceModule = PresenceModule(capsModule: capsModule)
        let mucModule = MUCModule(presenceModule: presenceModule)
        presenceModule.setOwnAvatarHash("avatar-hash")
        let (mock, client) = try await connectedClient(registering: [presenceModule, capsModule, mucModule])
        let sentBefore = await mock.sentBytes.count

        try await source.send(presenceModule: presenceModule, mucModule: mucModule)

        let sent = await mock.sentBytes.map { String(decoding: $0, as: UTF8.self) }
        let presence = try #require(sent[(source == .initial ? 0 : sentBefore)...].last { $0.contains("<presence") })
        #expect(presence.contains("<c xmlns=\"\(XMPPNamespaces.caps)\""))
        #expect(presence.contains("<c xmlns=\"\(XMPPNamespaces.caps2)\""))
        #expect(presence.contains("<x xmlns=\"\(XMPPNamespaces.vcardAvatarUpdate)\"><photo>avatar-hash</photo></x>"))

        await disconnectFast(client)
    }

    @Test(arguments: [
        ("bob@example.com/laptop", false, true),
        ("user@example.com/phone", false, false),
        ("user@example.com/phone", true, true),
        ("user@example.com/ducko", false, true)
    ])
    static func `only another own resource without the update element stops the hash being advertised`(
        from: String, carriesUpdate: Bool, advertises: Bool
    ) async throws {
        let presenceModule = PresenceModule()
        presenceModule.setOwnAvatarHash("avatar-hash")
        let (mock, client) = try await connectedClient(registering: [presenceModule])
        var received = XMPPPresence()
        received.from = JID.parse(from)
        if carriesUpdate {
            received.element.addChild(XMLElement(name: "x", namespace: XMPPNamespaces.vcardAvatarUpdate))
        }

        try presenceModule.handlePresence(received)
        try await presenceModule.broadcastPresence()

        let sent = await mock.sentBytes.map { String(decoding: $0, as: UTF8.self) }
        let presence = try #require(sent.last { $0.contains("<presence") })
        #expect(presence.contains("<photo>avatar-hash</photo>") == advertises)

        await disconnectFast(client)
    }

    /// The resource either goes offline or starts sending the update element.
    @Test(arguments: [true, false])
    static func `the hash is advertised again only once it is set after the last such resource stops`(goesOffline: Bool) async throws {
        let presenceModule = PresenceModule()
        presenceModule.setOwnAvatarHash("avatar-hash")
        let (_, client) = try await connectedClient(registering: [presenceModule])
        let phone = JID.parse("user@example.com/phone")
        var withholding = XMPPPresence()
        withholding.from = phone
        try presenceModule.handlePresence(withholding)
        var stopped = goesOffline ? XMPPPresence(type: .unavailable) : XMPPPresence()
        stopped.from = phone
        if !goesOffline {
            stopped.element.addChild(XMLElement(name: "x", namespace: XMPPNamespaces.vcardAvatarUpdate))
        }

        let isKnownWhileWithheld = presenceModule.knowsOwnAvatar
        try presenceModule.handlePresence(stopped)
        #expect(isKnownWhileWithheld)
        #expect(!presenceModule.knowsOwnAvatar)
        var beforeReread = XMPPPresence()
        presenceModule.decorate(&beforeReread)
        presenceModule.setOwnAvatarHash("reread-hash")
        var afterReread = XMPPPresence()
        presenceModule.decorate(&afterReread)

        #expect(beforeReread.element.child(named: "x", namespace: XMPPNamespaces.vcardAvatarUpdate)?.child(named: "photo") == nil)
        #expect(afterReread.element.xmlString.contains("<photo>reread-hash</photo>"))

        await disconnectFast(client)
    }

    /// The server keeps its presence state across a resume, so the resource goes on withholding the hash only through
    /// what the dropped stream's module carries over. A fresh session is sent every presence anew and starts clean.
    @Test(arguments: [true, false])
    static func `a resumed module keeps withholding the hash that a fresh session no longer does`(resumes: Bool) async throws {
        let dropped = PresenceModule()
        let (_, droppedClient) = try await connectedClient(registering: [dropped])
        var withholding = XMPPPresence()
        withholding.from = JID.parse("user@example.com/phone")
        try dropped.handlePresence(withholding)
        await disconnectFast(droppedClient)

        let next = PresenceModule(resuming: dropped.resumeState)
        next.setOwnAvatarHash("avatar-hash")
        var client: XMPPClient?
        if resumes {
            next.handleSessionEstablished(resumed: true)
        } else {
            (_, client) = try await connectedClient(registering: [next])
        }
        var presence = XMPPPresence()
        next.decorate(&presence)

        #expect(next.withholdsOwnAvatar == resumes)
        #expect(presence.element.xmlString.contains("<photo>avatar-hash</photo>") == !resumes)

        if let client {
            await disconnectFast(client)
        }
    }

    /// A presence the resumed stream sends before the vCard is read again still carries the hash. A resume the server
    /// turns down becomes a fresh session, which advertises no hash until the vCard is read again.
    @Test(arguments: [true, false])
    static func `only a resumed session advertises the own avatar the dropped module knew`(resumed: Bool) {
        let dropped = PresenceModule()
        dropped.setOwnAvatarHash("avatar-hash")
        let next = PresenceModule(resuming: dropped.resumeState)

        next.handleSessionEstablished(resumed: resumed)
        var presence = XMPPPresence()
        next.decorate(&presence)

        #expect(presence.element.xmlString.contains("<photo>avatar-hash</photo>") == resumed)
        #expect(next.knowsOwnAvatar == resumed)
    }

    @Test
    static func `the own avatar is known only between being set and reset`() {
        let module = PresenceModule()
        let onFreshSession = module.knowsOwnAvatar
        module.setOwnAvatarHash(nil)
        let onceSet = module.knowsOwnAvatar
        module.resetOwnAvatarHash()

        #expect(!onFreshSession)
        #expect(onceSet)
        #expect(!module.knowsOwnAvatar)
    }

    @Test(arguments: [true, false])
    static func `a read counts only when no withholding resource left since it began`(leavesDuringRead: Bool) throws {
        let module = PresenceModule()
        module.setUp(makeStubModuleContext())
        var available = XMPPPresence()
        available.from = JID.parse("user@example.com/phone")
        var unavailable = XMPPPresence(type: .unavailable)
        unavailable.from = available.from
        try module.handlePresence(available)

        let markBefore = module.ownAvatarMark
        try module.handlePresence(unavailable)
        let mark = leavesDuringRead ? markBefore : module.ownAvatarMark
        let counts = module.setOwnAvatarHash("hash", since: mark)

        #expect((module.ownAvatarMark == mark) == !leavesDuringRead)
        #expect(counts == !leavesDuringRead)
        #expect(module.knowsOwnAvatar == !leavesDuringRead)
    }

    /// The hash read since says nothing about the change the older mark belongs to.
    @Test
    static func `a hash that comes too late also drops the one a later read found`() throws {
        let module = PresenceModule()
        module.setUp(makeStubModuleContext())
        var available = XMPPPresence()
        available.from = JID.parse("user@example.com/phone")
        var unavailable = XMPPPresence(type: .unavailable)
        unavailable.from = available.from
        try module.handlePresence(available)
        let mark = module.ownAvatarMark
        try module.handlePresence(unavailable)
        module.setOwnAvatarHash("read since")

        let counts = module.setOwnAvatarHash("published", since: mark)

        #expect(!counts)
        #expect(!module.knowsOwnAvatar)
    }
}
