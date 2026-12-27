import DuckoTestSupport
import Testing
@testable import DuckoXMPP

private let offer = JingleAction.sessionInitiate.rawValue
private let accept = JingleAction.sessionAccept.rawValue
private let peer = JingleInitiatorHarness.peer

private func contents(_ xml: String) throws -> [XMLElement] {
    try CallFixtures.jingle(xml: "<jingle xmlns='urn:xmpp:jingle:1'>\(xml)</jingle>").elements
}

private func callOffer() throws -> [XMLElement] {
    try contents(CallFixtures.content())
}

private let fileOffer = JingleInitiatorHarness.fileContent(JingleFileDescription(name: "test.txt", size: 3))

private extension XMLElement {
    var elements: [XMLElement] {
        children.compactMap { if case let .element(child) = $0 { child } else { nil } }
    }
}

private extension JingleInitiatorHarness {
    /// Expects the IQ `id` to get an empty result.
    func expectResult(to id: String) async throws {
        #expect(try await sentStanza(matching: Self.isReply(to: id, type: "result")) != nil)
    }

    /// The reason of the session-terminate this side sent.
    func terminateReason() async throws -> CallEndReason? {
        let terminate = try #require(try await sentJingle(action: JingleAction.sessionTerminate.rawValue))
        return try CallEndReason(in: CallFixtures.received(#require(terminate.child(named: "jingle")).elements))
    }

    /// Places the call `sid-1` and waits until its offer is out, before which no peer can answer.
    func placeCall(in calls: JingleCallSessions, policy: JingleCandidatePolicy = .all) async throws {
        try calls.placeCall("sid-1", policy: policy)
        try #require(try await sentJingle(action: offer) != nil)
    }

    func sessionEvent<T: Sendable>(_ value: @escaping @Sendable (CallSessionEvent) -> T?) async throws -> T? {
        let event = try await event { if case let .callSessionChanged(event) = $0 { value(event) != nil } else { false } }
        guard case let .callSessionChanged(event) = event else { return nil }
        return value(event)
    }

    func offered() async throws -> (peer: FullJID, description: JingleCallDescription)? {
        try await sessionEvent { if case let .offered(_, peer, description) = $0 { (peer, description) } else { nil } }
    }

    func ending() async throws -> CallSessionEnding? {
        try await sessionEvent { if case let .ended(_, ending) = $0 { ending } else { nil } }
    }

    func outcome(of requestID: String) async throws -> JingleRequestOutcome? {
        try await sessionEvent { if case .answered(_, requestID, let outcome) = $0 { outcome } else { nil } }
    }

    var descriptionCount: Int {
        eventCount {
            switch $0 {
            case .callSessionChanged(.offered), .callSessionChanged(.accepted): true
            default: false
            }
        }
    }
}

enum JingleCallModuleTests {
    struct Routing {
        @Test
        func `A call offered under the sid of a received file gets a tie-break and the file can still be taken`() async throws {
            let harness = JingleInitiatorHarness(calls: JingleCallSessions())
            try harness.receiveOffer(sid: "sid-1")

            try harness.receive(action: offer, sid: "sid-1", payload: callOffer(), id: "call")

            try await harness.expectSingleError(to: "call", condition: "conflict", jingleCondition: "tie-break")
            try await harness.module.acceptFileTransfer(sid: "sid-1")
        }

        @Test
        func `A call offered under the sid of a file being sent gets a tie-break`() async throws {
            let harness = JingleInitiatorHarness(calls: JingleCallSessions())
            let sid = try await harness.initiate()

            try harness.receive(action: offer, sid: sid, payload: callOffer(), id: "call")

            try await harness.expectSingleError(to: "call", sid: sid, condition: "conflict", jingleCondition: "tie-break")
        }

        enum CallState: CaseIterable {
            case proposed, expected, running
        }

        @Test(arguments: CallState.allCases)
        func `A file offered under a call's sid gets a tie-break and is not announced`(state: CallState) async throws {
            let calls = JingleCallSessions()
            let harness = JingleInitiatorHarness(calls: calls)
            switch state {
            case .proposed: _ = calls.propose([.audio], id: "sid-1", to: peer.bareJID)
            case .expected: calls.proceed("sid-1", to: peer, policy: .all)
            case .running: try calls.placeCall("sid-1")
            }

            try harness.receive(action: offer, sid: "sid-1", payload: [fileOffer], id: "file")

            try await harness.expectSingleError(to: "file", condition: "conflict", jingleCondition: "tie-break")
            #expect(harness.receivedOffers().isEmpty)
        }

        @Test
        func `A file offered beside a call is announced`() throws {
            let calls = JingleCallSessions()
            let harness = JingleInitiatorHarness(calls: calls)
            try calls.placeCall("sid-1")

            try harness.receive(action: offer, sid: "sid-2", payload: [fileOffer])

            #expect(harness.receivedOffers().map(\.sid) == ["sid-2"])
        }

        @Test
        func `A call's peer can send requests for it, and its other devices cannot`() async throws {
            let calls = JingleCallSessions()
            let harness = JingleInitiatorHarness(calls: calls)
            try calls.placeCall("sid-1")
            let otherDevice = try #require(FullJID.parse("peer@example.com/phone"))

            try harness.receive(action: "session-info", sid: "sid-1", id: "peer")
            try harness.receive(action: "session-info", sid: "sid-1", id: "other", from: otherDevice)

            try await harness.expectResult(to: "peer")
            try await harness.expectSingleError(to: "other", condition: "item-not-found", jingleCondition: "unknown-session")
        }

        @Test
        func `Without a call module a call offer is declined`() async throws {
            let harness = JingleInitiatorHarness()

            try harness.receive(action: offer, sid: "sid-1", payload: callOffer(), id: "call")

            try await harness.expectResult(to: "call")
            #expect(try await harness.terminateReason()?.condition == .decline)
        }
    }

    struct Offers {
        enum Unexpected: CaseIterable {
            case neverProposed, fromSomeoneElse, takenByAnotherDevice, retracted
        }

        @Test(arguments: Unexpected.allCases)
        func `An offer nobody here expects gets unknown-session`(reason: Unexpected) async throws {
            let calls = JingleCallSessions()
            let harness = JingleInitiatorHarness(calls: calls)
            var sender = peer
            switch reason {
            case .neverProposed:
                break
            case .fromSomeoneElse:
                calls.proceed("sid-1", to: peer, policy: .all)
                sender = try #require(FullJID.parse("stranger@example.com/res"))
            case .takenByAnotherDevice:
                calls.ring("sid-1", to: peer)
            case .retracted:
                calls.proceed("sid-1", to: peer, policy: .all)
                calls.end("sid-1")
            }

            try harness.receive(action: offer, sid: "sid-1", payload: callOffer(), id: "call", from: sender)

            try await harness.expectSingleError(to: "call", condition: "item-not-found", jingleCondition: "unknown-session")
            #expect(harness.descriptionCount == 0)
        }

        @Test
        func `The caller's offer is taken from another resource, and only once`() async throws {
            let calls = JingleCallSessions()
            let harness = JingleInitiatorHarness(calls: calls)
            let reconnected = try #require(FullJID.parse("peer@example.com/after-reconnect"))
            calls.proceed("sid-1", to: peer, policy: .all)

            try harness.receive(action: offer, sid: "sid-1", payload: callOffer(), id: "first", from: reconnected)
            try harness.receive(action: offer, sid: "sid-1", payload: callOffer(), id: "second", from: reconnected)

            try await harness.expectResult(to: "first")
            #expect(try await harness.offered()?.peer == reconnected)
            try await harness.expectSingleError(to: "second", condition: "conflict", jingleCondition: "tie-break")
            #expect(harness.descriptionCount == 1)
        }

        @Test
        func `An offer with video is accepted with both contents`() async throws {
            let calls = JingleCallSessions()
            let harness = JingleInitiatorHarness(calls: calls)
            calls.proceed("sid-1", to: peer, policy: .all)
            try harness.receive(action: offer, sid: "sid-1", payload: CallFixtures.offer("engine-video-offer").elements(under: .all))
            let offered = try #require(try await harness.offered()?.description)

            try calls.acceptSession("sid-1", with: JingleCallDescription(answer: CallFixtures.sdp("engine-video-answer"), to: offered))

            let accepted = try #require(try await harness.sentJingle(action: accept)?.child(named: "jingle"))
            #expect(accepted.attribute("responder") == "user@example.com/res")
            #expect(accepted.children(named: "content").map { $0.child(named: "description")?.attribute("media") } == ["audio", "video"])
        }

        struct Refusal: Sendable {
            let content: String
            let reason: CallEndReason.Condition
        }

        @Test(arguments: [
            Refusal(content: CallFixtures.content(transport: ""), reason: .securityError),
            Refusal(content: CallFixtures.content(media: "video"), reason: .unsupportedApplications)
        ])
        func `An offer this side cannot use ends the session with its reason and reaches nobody`(refusal: Refusal) async throws {
            let calls = JingleCallSessions()
            let harness = JingleInitiatorHarness(calls: calls)
            calls.proceed("sid-1", to: peer, policy: .all)

            try harness.receive(action: offer, sid: "sid-1", payload: contents(refusal.content), id: "call")

            try await harness.expectResult(to: "call")
            #expect(try await harness.terminateReason()?.condition == refusal.reason)
            guard case let .refused(reason) = try await harness.ending() else {
                Issue.record("The call did not end as refused")
                return
            }
            #expect(reason.condition == refusal.reason)
            #expect(harness.descriptionCount == 0)
            #expect(!calls.holds("sid-1"))
        }

        @Test
        func `A malformed offer gets bad-request and ends the call`() async throws {
            let calls = JingleCallSessions()
            let harness = JingleInitiatorHarness(calls: calls)
            calls.proceed("sid-1", to: peer, policy: .all)

            try harness.receive(action: offer, sid: "sid-1", payload: contents(CallFixtures.content(credentials: "ufrag='abcd'")), id: "call")

            try await harness.expectSingleError(to: "call", condition: "bad-request")
            #expect(try await harness.ending() != nil)
        }
    }

    struct Accepts {
        @Test
        func `The peer's accept is announced once, and a second one is out of order`() async throws {
            let calls = JingleCallSessions()
            let harness = JingleInitiatorHarness(calls: calls)
            try await harness.placeCall(in: calls)

            try harness.receive(action: accept, sid: "sid-1", payload: callOffer(), id: "first")
            try harness.receive(action: accept, sid: "sid-1", payload: callOffer(), id: "second")

            try await harness.expectResult(to: "first")
            try await harness.expectSingleOutOfOrderError(to: "second", sid: "sid-1")
            #expect(harness.descriptionCount == 1)
        }

        /// The peer cannot leave out a fingerprint by naming a bundle that was never offered.
        @Test(arguments: ["", JingleXML.bundle("0", "9")])
        func `An accept without a fingerprint ends the session for security and reaches nobody`(bundle: String) async throws {
            let calls = JingleCallSessions()
            let harness = JingleInitiatorHarness(calls: calls)
            try await harness.placeCall(in: calls)

            try harness.receive(action: accept, sid: "sid-1", payload: contents(bundle + CallFixtures.content(transport: "")), id: "accept")

            try await harness.expectResult(to: "accept")
            #expect(try await harness.terminateReason()?.condition == .securityError)
            let terminate = try await harness.sentJingle(action: "session-terminate")
            #expect(terminate?.child(named: "jingle")?.child(named: "reason")?.child(named: "crypto-required", namespace: XMPPNamespaces.jingleRTPErrors) != nil)
            #expect(harness.descriptionCount == 0)
        }
    }

    struct RunningSession {
        @Test(arguments: [("", nil), ("<mute xmlns='urn:xmpp:jingle:apps:rtp:info:1' name='0' creator='initiator'/>", nil),
                          ("<ringing xmlns='urn:xmpp:jingle:apps:rtp:info:1'/>", nil), ("<dance xmlns='urn:xmpp:jingle:apps:rtp:info:1'/>", "unsupported-info"),
                          ("<mute xmlns='urn:example:info'/>", "unsupported-info")] as [(String, String?)])
        func `A session-info is acknowledged when XEP-0167 defines it`(payload: String, error: String?) async throws {
            let calls = JingleCallSessions()
            let harness = JingleInitiatorHarness(calls: calls)
            try await harness.placeCall(in: calls)

            try harness.receive(action: "session-info", sid: "sid-1", payload: contents(payload), id: "info")

            if let error {
                try await harness.expectSingleError(to: "info", condition: "feature-not-implemented", jingleCondition: error)
            } else {
                try await harness.expectResult(to: "info")
            }
        }

        @Test
        func `A transport-info waits for its answer, which goes out before the candidates that follow from it`() async throws {
            let calls = JingleCallSessions()
            let harness = JingleInitiatorHarness(calls: calls)
            try await harness.placeCall(in: calls)
            let restart = try CallFixtures.restart().compactMap { $0.element(under: .all) }

            try harness.receive(action: "transport-info", sid: "sid-1", payload: restart, id: "restart")

            let request = try #require(try await harness.sessionEvent { if case let .requested(request) = $0 { request } else { nil } })
            guard case let .transports(updates) = request.change else {
                Issue.record("The transport-info was taken for something else")
                return
            }
            #expect(updates.map(\.name) == ["0", "1"])
            #expect(harness.sentStanzaCount { $0.attribute("id") == "restart" } == 0)
            calls.accept(request)
            try calls.sendCandidates(CallFixtures.candidates(), of: "sid-1")
            #expect(try await harness.sentJingle(action: "transport-info") != nil)
            #expect(harness.sentStanzaCount(matching: JingleInitiatorHarness.isReply(to: "restart", type: "result")) == 1)
        }

        struct RefusedRequest: Sendable {
            let refusal: JingleRequestRefusal
            let condition: String
            var jingleCondition: String?
        }

        @Test(arguments: [
            RefusedRequest(refusal: .tieBreak, condition: "conflict", jingleCondition: "tie-break"),
            RefusedRequest(refusal: .unknownContent, condition: "item-not-found"),
            RefusedRequest(refusal: .malformed, condition: "bad-request"),
            RefusedRequest(refusal: .outOfOrder, condition: "unexpected-request", jingleCondition: "out-of-order"),
            RefusedRequest(refusal: .unsupported, condition: "feature-not-implemented")
        ])
        func `A refused transport-info gets the error for it`(refused: RefusedRequest) async throws {
            let calls = JingleCallSessions()
            let harness = JingleInitiatorHarness(calls: calls)
            try await harness.placeCall(in: calls)
            try harness.receive(action: "transport-info", sid: "sid-1", payload: contents(CallFixtures.content()), id: "restart")
            let request = try #require(try await harness.sessionEvent { if case let .requested(request) = $0 { request } else { nil } })

            calls.refuse(request, with: refused.refusal)

            try await harness.expectSingleError(to: "restart", condition: refused.condition, jingleCondition: refused.jingleCondition)
        }

        @Test(arguments: [("ice-udp:1", "", "security-error"), ("raw-udp:1", CallFixtures.fingerprint, "unsupported-transports")])
        func `An added content that no media could use is rejected without its addresses and reaches nobody`(
            transport: String, fingerprint: String, reason: String
        ) async throws {
            let calls = JingleCallSessions()
            let harness = JingleInitiatorHarness(calls: calls)
            try await harness.placeCall(in: calls)

            try harness.receive(
                action: "content-add", sid: "sid-1",
                payload: contents(CallFixtures.content(name: "1", media: "video", transport: fingerprint).replacing("ice-udp:1", with: transport)), id: "add"
            )

            try await harness.expectResult(to: "add")
            let reject = try #require(try await harness.sentJingle(action: "content-reject")?.child(named: "jingle"))
            let content = try #require(reject.child(named: "content"))
            #expect(content.attribute("name") == "1")
            #expect(content.child(named: "description")?.attribute("media") == "video")
            #expect(content.child(named: "transport")?.attributes.isEmpty == true)
            #expect(CallEndReason(in: reject)?.condition.rawValue == reason)
            #expect(harness.descriptionCount == 0)
        }

        /// What the peer asked for, in short.
        private static func summary(of change: JingleChangeRequest.Change) -> String {
            switch change {
            case let .transports(updates): "transports \(updates.map(\.name))"
            case let .add(contents): "add \(summary(of: contents))"
            case let .accept(contents): "accept \(summary(of: contents))"
            case let .reject(names): "reject \(names)"
            case let .modify(senders): "modify \(senders.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" })"
            case let .remove(names): "remove \(names)"
            }
        }

        private static func summary(of contents: JingleCallDescription) -> String {
            "\(contents.contents.map { "\($0.name) \($0.senders)" }) \(contents.bundle?.names ?? [])"
        }

        struct ContentAction: Sendable {
            let action: String
            let payload: String
            let change: String
        }

        /// The modify without `senders` is what Conversations sends when it means both.
        @Test(arguments: [
            ContentAction(
                action: "content-add", payload: JingleXML.bundle("0", "1") + CallFixtures.content(name: "1", media: "video"),
                change: #"add ["1 both"] ["0", "1"]"#
            ),
            ContentAction(
                action: "content-accept", payload: JingleXML.bundle("0", "1") + CallFixtures.content(name: "1", media: "video"),
                change: #"accept ["1 both"] ["0", "1"]"#
            ),
            ContentAction(action: "content-reject", payload: "<content creator='initiator' name='1'/>", change: #"reject ["1"]"#),
            ContentAction(
                action: "content-modify", payload: "<content creator='initiator' name='1' senders='responder'/>", change: #"modify ["1 responder"]"#
            ),
            ContentAction(
                action: "content-modify",
                payload: "<content creator='initiator' name='1'><description xmlns='urn:xmpp:jingle:apps:rtp:1' media='video'/><transport xmlns='urn:xmpp:jingle:transports:ice-udp:1'/></content>",
                change: #"modify ["1 both"]"#
            ),
            ContentAction(action: "content-remove", payload: "<content creator='initiator' name='1'/>", change: #"remove ["1"]"#)
        ])
        func `Every change of the contents waits for its answer`(content: ContentAction) async throws {
            let calls = JingleCallSessions()
            let harness = JingleInitiatorHarness(calls: calls)
            try await harness.placeCall(in: calls)

            try harness.receive(action: content.action, sid: "sid-1", payload: contents(content.payload), id: "change")

            let request = try #require(try await harness.sessionEvent { if case let .requested(request) = $0 { request } else { nil } })
            #expect(Self.summary(of: request.change) == content.change)
            #expect(harness.sentStanzaCount { $0.attribute("id") == "change" } == 0)
            calls.accept(request)
            try await harness.expectResult(to: "change")
        }

        @Test(arguments: [
            ("conversations-content-add", "content-add", #"add ["1 both"] ["0", "1"]"#),
            ("conversations-content-accept", "content-accept", #"accept ["1 both"] ["0", "1"]"#),
            ("dino-content-add", "content-add", #"add ["video responder"] []"#), ("dino-content-accept", "content-accept", #"accept ["1 initiator"] []"#)
        ])
        func `Another app's own words about an added video are understood`(name: String, action: String, change: String) async throws {
            let calls = JingleCallSessions()
            let harness = JingleInitiatorHarness(calls: calls)
            try await harness.placeCall(in: calls)

            try harness.receive(action: action, sid: "sid-1", payload: CallFixtures.jingle(name).elements, id: "change")

            let request = try #require(try await harness.sessionEvent { if case let .requested(request) = $0 { request } else { nil } })
            #expect(Self.summary(of: request.change) == change)
        }

        @Test(arguments: [
            ("content-accept", "<content creator='initiator' name='1'/>"), ("content-reject", ""), ("content-remove", "<content name='1'/>"),
            ("content-modify", "<content creator='initiator' name='1' senders='nobody'/>"),
            ("content-modify", "<content creator='initiator' name='1'/><content creator='responder' name='1'/>")
        ])
        func `A change of the contents that cannot be read gets bad-request`(action: String, payload: String) async throws {
            let calls = JingleCallSessions()
            let harness = JingleInitiatorHarness(calls: calls)
            try await harness.placeCall(in: calls)

            try harness.receive(action: action, sid: "sid-1", payload: contents(payload), id: "change")

            try await harness.expectSingleError(to: "change", condition: "bad-request")
        }

        @Test(arguments: [
            ("<mute xmlns='urn:xmpp:jingle:apps:rtp:info:1' name='1' creator='initiator'/>", "true 1"), ("<mute xmlns='urn:xmpp:jingle:apps:rtp:info:1'/>", "true all"),
            ("<unmute xmlns='urn:xmpp:jingle:apps:rtp:info:1' name='1'/>", "false 1"), ("<active xmlns='urn:xmpp:jingle:apps:rtp:info:1'/>", "false all")
        ])
        func `A peer that stops or resumes sending is reported`(payload: String, expected: String) async throws {
            let calls = JingleCallSessions()
            let harness = JingleInitiatorHarness(calls: calls)
            try await harness.placeCall(in: calls)

            try harness.receive(action: "session-info", sid: "sid-1", payload: contents(payload))

            let change = try await harness.sessionEvent { if case let .muteChanged(_, isMuted, name) = $0 { "\(isMuted) \(name ?? "all")" } else { nil } }
            #expect(change == expected)
        }

        /// The names and creators as the peer knows them, and the complete bundle where XEP-0338 asks for it.
        @Test
        func `Own changes of the contents are sent as their specs have them`() async throws {
            let calls = JingleCallSessions()
            let harness = JingleInitiatorHarness(calls: calls)
            try await harness.placeCall(in: calls)
            let video = try #require(CallFixtures.offer("engine-video-offer").contents.first { $0.description.media == .video })
            let description = try JingleCallDescription(author: .initiator, contents: [video], bundle: JingleBundle(names: ["0", video.name]))

            _ = try calls.addContents(description, to: "sid-1")
            _ = try calls.acceptContents(description, of: "sid-1")
            calls.rejectContents([video], of: "sid-1", reason: CallEndReason(.unsupportedApplications))
            _ = calls.modifyContent(video, to: .both, of: "sid-1")
            calls.tellMuted(true, video, of: "sid-1")

            for action in ["content-add", "content-accept"] {
                let jingle = try #require(try await harness.sentJingle(action: action)?.child(named: "jingle"))
                let group = try #require(jingle.child(named: "group", namespace: XMPPNamespaces.jingleGrouping))
                #expect(group.children(named: "content").map { $0.attribute("name") } == ["0", video.name])
                #expect(jingle.children(named: "content").map { $0.attribute("senders") } == ["both"])
            }
            let reject = try #require(try await harness.sentJingle(action: "content-reject")?.child(named: "jingle"))
            #expect(CallEndReason(in: reject)?.condition == .unsupportedApplications)
            #expect(reject.child(named: "content")?.child(named: "transport")?.attributes.isEmpty == true)
            let modify = try await harness.sentJingle(action: "content-modify")?.child(named: "jingle")?.child(named: "content")
            #expect(modify?.attributes == ["creator": "initiator", "name": video.name, "senders": "both"])
            let info = try await harness.sentJingle(action: "session-info")?.child(named: "jingle")?.child(named: "mute", namespace: XMPPNamespaces.jingleRTPInfo)
            #expect(info?.attributes == ["creator": "initiator", "name": video.name])
        }

        @Test
        func `Another transport is rejected and the call goes on`() async throws {
            let calls = JingleCallSessions()
            let harness = JingleInitiatorHarness(calls: calls)
            try await harness.placeCall(in: calls)
            let replacement = "<content creator='initiator' name='0'><transport xmlns='urn:xmpp:jingle:transports:raw-udp:1'/></content>"

            try harness.receive(action: "transport-replace", sid: "sid-1", payload: contents(replacement), id: "replace")

            try await harness.expectResult(to: "replace")
            let reject = try #require(try await harness.sentJingle(action: "transport-reject")?.child(named: "jingle"))
            #expect(reject.child(named: "content")?.attribute("name") == "0")
            #expect(calls.hasSession("sid-1"))
        }

        @Test
        func `The peer's session-terminate ends the call with its reason, and later requests find no session`() async throws {
            let calls = JingleCallSessions()
            let harness = JingleInitiatorHarness(calls: calls)
            try await harness.placeCall(in: calls)

            try harness.receive(action: "session-terminate", sid: "sid-1", payload: [CallEndReason(.success).element], id: "end")
            try harness.receive(action: "session-info", sid: "sid-1", id: "late")

            try await harness.expectResult(to: "end")
            guard case let .byPeer(reason) = try await harness.ending() else {
                Issue.record("The call did not end by the peer")
                return
            }
            #expect(reason?.condition == .success)
            try await harness.expectSingleError(to: "late", condition: "item-not-found", jingleCondition: "unknown-session")
        }

        @Test
        func `Only addresses the call's policy allows are sent`() async throws {
            let calls = JingleCallSessions()
            let harness = JingleInitiatorHarness(calls: calls)

            try await harness.placeCall(in: calls, policy: .relayOnly)
            try calls.sendCandidates(CallFixtures.candidates(JingleXML.hostCandidateLine), of: "sid-1")
            try calls.sendCandidates(CallFixtures.candidates(CallFixtures.relayCandidate), of: "sid-1")

            let relay = try #require(try await harness.sentJingle(action: "transport-info"))
            let initiate = try #require(try await harness.sentJingle(action: offer))
            #expect(relay.xmlString.contains("198.51.100.200"))
            #expect(!initiate.xmlString.contains("<candidate"))
            #expect(harness.sentJingleCount(action: "transport-info") == 1)
        }
    }

    struct Replies {
        private let clock = ManualClock()
        private let calls: JingleCallSessions
        private let harness: JingleInitiatorHarness

        init() throws {
            let clock = clock
            self.calls = JingleCallSessions(timing: JingleCallTiming(now: { clock.now }, sleep: { try await clock.sleep(for: $0) }))
            self.harness = JingleInitiatorHarness(calls: calls)
            try calls.placeCall("sid-1")
        }

        private static func error(_ condition: String, jingleCondition: String? = nil) -> String {
            let jingle = jingleCondition.map { "<\($0) xmlns='urn:xmpp:jingle:errors:1'/>" } ?? ""
            return "<error type='cancel'><\(condition) xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/>\(jingle)</error>"
        }

        /// Answers the request `action` this side sent. Returns whether the calls took the reply.
        @discardableResult
        private func answer(_ action: String, error: String? = nil, from sender: String = peer.description) async throws -> Bool {
            let id = try #require(try await harness.sentJingle(action: action)?.attribute("id"))
            let type = error == nil ? "result" : "error"
            return try harness.callModule?.handleIQ(XMPPIQ(element: stanza("<iq type='\(type)' id='\(id)' from='\(sender)'>\(error ?? "")</iq>"))) ?? false
        }

        @Test
        func `An error to the offer ends the call, unless someone else sent it`() async throws {
            let taken = try await answer(offer, error: Self.error("service-unavailable"), from: "peer@example.com/other")
            #expect(!taken)
            #expect(calls.holds("sid-1"))

            try await answer(offer, error: Self.error("service-unavailable"))

            guard case let .failed(error) = try await harness.ending() else {
                Issue.record("The call did not end with the error")
                return
            }
            #expect(error.condition == .serviceUnavailable)
            #expect(!calls.holds("sid-1"))
        }

        @Test(arguments: [("service-unavailable", nil), ("item-not-found", "unknown-session")] as [(String, String?)])
        func `An error to candidates ends the call only when the peer no longer knows it`(condition: String, jingle: String?) async throws {
            try calls.sendCandidates(CallFixtures.candidates(), of: "sid-1")

            try await answer("transport-info", error: Self.error(condition, jingleCondition: jingle))

            #expect(calls.holds("sid-1") == (jingle == nil))
        }

        @Test
        func `The outcome of a restart is reported`() async throws {
            let id = try #require(try calls.restartICE(CallFixtures.restart(), of: "sid-1"))
            try await answer("transport-info", error: Self.error("conflict", jingleCondition: "tie-break"))

            guard case let .refused(error) = try await harness.outcome(of: id) else {
                Issue.record("The restart was not refused")
                return
            }
            #expect(error.applicationCondition?.name == "tie-break")
            #expect(calls.holds("sid-1"))
        }

        @Test
        func `Only connected time counts towards the 30 seconds a restart may stay unanswered`() async throws {
            let module = try #require(harness.callModule)
            let id = try #require(try calls.restartICE(CallFixtures.restart(), of: "sid-1"))
            try await eventually { clock.pendingCount == 1 }

            clock.advance(by: .seconds(20))
            await module.handleDisconnect()
            try await eventually { clock.pendingCount == 0 }
            clock.advance(by: .seconds(60))
            module.handleSessionEstablished(resumed: true)
            try await eventually { clock.pendingCount == 1 }
            clock.advance(by: .seconds(5))
            #expect(clock.pendingCount == 1)

            clock.advance(by: .seconds(6))

            guard case .unanswered = try await harness.outcome(of: id) else {
                Issue.record("The restart did not run out")
                return
            }
            #expect(calls.holds("sid-1"))
        }
    }
}
