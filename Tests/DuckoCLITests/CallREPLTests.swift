import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCLI
@testable import DuckoCore
@testable import DuckoXMPP

/// `/calls` and `/decline-call` on an account that is connected, while others call and the user calls from another device.
@MainActor
struct CallREPLTests {
    private let environment = AppEnvironment(store: MockPersistenceStore(), transcripts: MockTranscriptStore(), credentialStore: NullCredentialStore())
    private let accountID: UUID

    init() async throws {
        self.accountID = try await environment.accountService.createAccount(jidString: "alice@example.com", host: "example.com", port: 5222)
        environment.accountService.connectionStates[accountID] = try .connected(#require(FullJID.parse("alice@example.com/cli")))
    }

    private func context(_ formatter: some CLIFormatter = PlainFormatter()) throws -> REPLContext {
        try REPLContext(formatter: formatter, environment: environment, accountID: accountID, accountJID: #require(BareJID.parse("alice@example.com")))
    }

    /// Has `caller` call this account, `age` ago.
    private func receiveCall(_ id: String, from caller: String, age: TimeInterval = 0, accountID: UUID? = nil) throws {
        let accountID = accountID ?? self.accountID
        var message = CallMessage(id: id, action: .propose([.audio])).message(to: .bare(environment.accountService.accounts.first { $0.id == accountID }!.jid), stanzaID: id)
        message.from = try .full(#require(FullJID.parse("\(caller)/phone")))
        let stamp = Date(timeIntervalSinceNow: -age).formatted(.iso8601)
        message.element.addChild(DuckoXMPP.XMLElement(name: "delay", namespace: XMPPNamespaces.delay, attributes: ["from": "example.com", "stamp": stamp]))
        environment.callService.receiveCallEvent(.messageReceived(message), accountID: accountID)
    }

    /// Has the user call `peer` from another device.
    private func placeCallElsewhere(_ id: String, to peer: String) throws {
        let message = try CallMessage(id: id, action: .propose([.audio])).message(to: .bare(#require(BareJID.parse(peer))), stanzaID: id)
        environment.callService.receiveCallEvent(.messageCarbonSent(ForwardedMessage(message: message, timestamp: nil)), accountID: accountID)
    }

    private func openCallIDs() -> [String] {
        environment.callService.calls.map(\.callID)
    }

    @Test
    func `open calls are listed oldest first, with who called and the id to decline`() throws {
        try receiveCall("in", from: "bob@example.com")
        try placeCallElsewhere("out", to: "carol@example.com")

        let lines = try callsREPLLines(context: context())
        let records = try jsonRecords(callsREPLLines(context: context(JSONFormatter())).joined(separator: "\n"))

        #expect(lines.map { $0.drop { $0 != "]" } } == [
            "] <- bob@example.com: Audio call, waiting for an answer (id: in)", "] -> carol@example.com: Audio call, waiting for an answer (id: out)"
        ])
        let shared = ["type": "call", "media": "audio", "state": "waiting", "account": accountID.uuidString]
        #expect(records.map { $0.filter { $0.key != "timestamp" } } == [
            shared.merging(["call_id": "in", "direction": "incoming", "from": "bob@example.com"]) { $1 },
            shared.merging(["call_id": "out", "direction": "outgoing", "to": "carol@example.com"]) { $1 }
        ])
    }

    @Test
    func `without open calls, or with those of another account only, the list says so`() async throws {
        let other = try await environment.accountService.createAccount(jidString: "work@example.com", host: "example.com", port: 5222)
        try receiveCall("in", from: "bob@example.com", accountID: other)

        #expect(try callsREPLLines(context: context()) == ["No open calls."])
        #expect(try jsonRecords(callsREPLLines(context: context(JSONFormatter())).joined()) == [["type": "calls_empty", "account": accountID.uuidString]])
    }

    @Test
    func `without an id the newest incoming call is declined`() throws {
        try receiveCall("first", from: "bob@example.com")
        try receiveCall("second", from: "carol@example.com")
        try placeCallElsewhere("out", to: "dave@example.com")

        let line = try declineCallREPLLine("", context: context(JSONFormatter()))

        #expect(try jsonRecords(line) == [[
            "type": "command_result", "action": "decline_call", "call_id": "second", "from": "carol@example.com", "message": "Declined the call from carol@example.com."
        ]])
        #expect(openCallIDs() == ["first", "out"])
    }

    @Test
    func `an id picks the call to decline`() throws {
        try receiveCall("first", from: "bob@example.com")
        try receiveCall("second", from: "carol@example.com")

        #expect(try declineCallREPLLine("first", context: context()) == "Declined the call from bob@example.com.")
        #expect(openCallIDs() == ["second"])
    }

    @Test
    func `a call that cannot be declined says why and stays open`() throws {
        #expect(try declineCallREPLLine("", context: context()) == "error: No incoming call is waiting for an answer.")

        try placeCallElsewhere("out", to: "dave@example.com")
        try receiveCall("same", from: "bob@example.com")
        try receiveCall("same", from: "carol@example.com")

        #expect(try declineCallREPLLine("gone", context: context()) == "error: Call not found: gone. It may have ended.")
        #expect(try declineCallREPLLine("out", context: context()) == "error: You placed this call on another device. End it there.")
        #expect(try declineCallREPLLine("same", context: context())
            == "error: Several people are calling with the id same. Use /decline-call without an id to decline the newest call.")
        #expect(openCallIDs() == ["out", "same", "same"])
    }

    @Test
    func `a call is not declined while the account is offline, when the caller would not learn of it`() throws {
        try receiveCall("in", from: "bob@example.com")
        environment.accountService.connectionStates[accountID] = .disconnected

        #expect(try declineCallREPLLine("in", context: context()) == "error: \(CallError.notConnected.localizedDescription)")
        #expect(openCallIDs() == ["in"])
    }

    @Test(arguments: [
        (CallRecord(callID: "c1", outcome: .answeredElsewhere), ["call_id": "c1", "media": "audio", "outcome": "answered_elsewhere"]),
        (CallRecord(callID: "c1", media: [.audio, .video], outcome: .answered, length: 754, problem: .connectionLost),
         ["call_id": "c1", "media": "audio,video", "outcome": "answered", "length": "754", "problem": "Connection lost"]),
        (CallRecord(callID: "c1"), ["call_id": "c1", "media": "audio"])
    ])
    func `a stored call prints its text, and in JSON what is known of it`(call: CallRecord, expected: [String: String]) throws {
        let message = ChatMessage(
            id: UUID(), conversationID: UUID(), fromJID: "bob@example.com", body: call.summary, timestamp: Date(), isOutgoing: false,
            isDelivered: false, isEdited: false, type: "chat", call: call
        )

        #expect(PlainFormatter().formatMessage(message).hasSuffix("] <- bob@example.com: \(call.summary)"))
        let json = JSONFormatter().formatMessage(message)
        expectSnakeCaseKeys(json)
        let record = try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        #expect(record["type"] as? String == "message")
        #expect(record["body"] as? String == call.summary)
        #expect(record["call"] as? [String: String] == expected)
    }

    // MARK: - The Built CLI

    /// Delivers a call just ahead of the first roster, so that a command that waited for the roster finds the call.
    private struct CallingContact: LoopbackIQResponder {
        private var hasCalled = false

        mutating func reply(to element: DuckoXMPP.XMLElement, id: String) -> String? {
            guard let roster = EmptyRoster().reply(to: element, id: id) else { return nil }
            defer { hasCalled = true }
            return hasCalled ? roster : """
            <message type='chat' from='bob@example.com/phone' to='alice@example.com'><propose xmlns='urn:xmpp:jingle-message:0' id='c1'>\
            <description xmlns='urn:xmpp:jingle:apps:rtp:1' media='audio'/></propose></message>\(roster)
            """
        }
    }

    @Test
    func `declining a call sends the caller a reject and stores the call as declined`() async throws {
        try await withLoopbackServer(responder: CallingContact(), profile: "decline-call") { server, profile in
            let run = try await profile.run(["interactive", "--output", "json"], input: "/roster\n/calls\n/decline-call\n/calls\nquit\n")

            #expect(run.reason == .exit && run.exitCode == 0, Comment(rawValue: run.output + run.errors))
            // The event prints from a task of its own, so its place among the commands' records is open.
            let records = try jsonRecords(run.output).filter { $0["type"]?.hasPrefix("call") == true || $0["type"] == "command_result" }
            #expect(records.compactMap { $0["type"] }.sorted() == ["call", "call_proposed", "calls_empty", "command_result"], Comment(rawValue: run.output))
            #expect(Set(records.compactMap { $0["call_id"] }) == ["c1"])
            let sent = await server.messages.filter { CallMessage(XMPPMessage(element: $0)) != nil }
            #expect(sent.map { CallMessage(XMPPMessage(element: $0)) } == [CallMessage(id: "c1", action: .reject(CallEndReason(.decline)))])
            #expect(sent.first?.attribute("to") == "bob@example.com/phone")

            let history = try await profile.run(["history", "bob@example.com", "--output", "plain"])
            #expect(history.output.hasSuffix("] <- bob@example.com: Audio call, declined\n"), Comment(rawValue: history.output))
        }
    }
}
