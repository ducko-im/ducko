import Dispatch
import DuckoCore
import Foundation
import Network
import Testing
@testable import DuckoXMPP

/// Answers the IQs a `LoopbackXMPPServer` test cares about.
protocol LoopbackIQResponder: Sendable {
    /// The reply to the IQ `element` with `id`, or nil to leave it to the server's default answer.
    mutating func reply(to element: DuckoXMPP.XMLElement, id: String) -> String?
}

/// Leaves every IQ to the server's default answer.
struct NoReplies: LoopbackIQResponder {
    func reply(to _: DuckoXMPP.XMLElement, id _: String) -> String? {
        nil
    }
}

/// Answers a roster get with an empty roster, and leaves every other IQ to the server's default answer.
struct EmptyRoster: LoopbackIQResponder {
    func reply(to element: DuckoXMPP.XMLElement, id: String) -> String? {
        guard element.child(named: "query", namespace: XMPPNamespaces.roster) != nil, XMPPIQ(element: element).type == "get" else { return nil }
        return "<iq type='result' id='\(id)'><query xmlns='jabber:iq:roster' ver='empty'/></iq>"
    }
}

/// How a `LoopbackXMPPServer` with stream management (XEP-0198) takes a request for its acknowledgement: it says what it
/// received, or nothing.
enum LoopbackAcknowledgement {
    case answered, withheld
}

/// A plaintext XMPP server on a loopback port that offers `mechanisms`, signs in any credentials and binds
/// `alice@example.com/fixture`. It confirms other sets, bounces other gets with `service-unavailable`, and lets
/// `responder` answer first. A room join is confirmed with the occupant's own presence. It has stream management only
/// when `acknowledgement` is given.
actor LoopbackXMPPServer<Responder: LoopbackIQResponder> {
    private let queue = DispatchQueue(label: "ducko.loopback-xmpp")
    private var listener: NWListener?
    private var connection: NWConnection?
    private var parser = XMPPStreamParser()
    private(set) var authenticated = false
    private var responder: Responder
    private let mechanisms: [String]
    private let acknowledgement: LoopbackAcknowledgement?
    /// The stanzas received since stream management was turned on.
    private var handledStanzas = 0
    private(set) var sawStreamClose = false
    /// The message stanzas received.
    private(set) var messages: [DuckoXMPP.XMLElement] = []
    /// The room joins received.
    private(set) var joins: [DuckoXMPP.XMLElement] = []

    init(responder: Responder, mechanisms: [String] = ["PLAIN"], acknowledgement: LoopbackAcknowledgement? = nil) {
        self.responder = responder
        self.mechanisms = mechanisms
        self.acknowledgement = acknowledgement
    }

    /// The responder as its replies so far left it.
    var currentResponder: Responder {
        responder
    }

    func start() async throws -> UInt16 {
        let listener = try NWListener(using: .tcp, on: .any)
        self.listener = listener
        listener.newConnectionHandler = { connection in Task { await self.accept(connection) } }
        let states = AsyncThrowingStream<UInt16, Error>.makeStream()
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready:
                if let port = listener.port { states.continuation.yield(port.rawValue); states.continuation.finish() }
            case let .failed(error): states.continuation.finish(throwing: error)
            case .cancelled: states.continuation.finish(throwing: CancellationError())
            case .setup, .waiting: break
            @unknown default: break
            }
        }
        listener.start(queue: queue)
        for try await port in states.stream {
            return port
        }
        throw CancellationError()
    }

    private func accept(_ connection: NWConnection) {
        self.connection = connection
        authenticated = false
        parser = XMPPStreamParser()
        connection.start(queue: queue)
        receive()
    }

    private func receive() {
        connection?.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, complete, error in
            Task { await self.received(data, ended: complete || error != nil) }
        }
    }

    private func received(_ data: Data?, ended: Bool) {
        if let data {
            for event in parser.parse(Array(data)) {
                switch event {
                case .streamOpened:
                    send("<stream:stream xmlns='jabber:client' xmlns:stream='http://etherx.jabber.org/streams' from='example.com' version='1.0'><stream:features>" + (authenticated ? sessionFeatures : offeredMechanisms) + "</stream:features>")
                case let .stanzaReceived(element): handle(element)
                case .streamClosed:
                    sawStreamClose = true
                    send("</stream:stream>")
                case .error: break
                }
            }
        }
        if !ended { receive() }
    }

    private var offeredMechanisms: String {
        "<mechanisms xmlns='urn:ietf:params:xml:ns:xmpp-sasl'>" + mechanisms.map { "<mechanism>\($0)</mechanism>" }.joined() + "</mechanisms>"
    }

    private var sessionFeatures: String {
        "<bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'/>" + (acknowledgement == nil ? "" : "<sm xmlns='urn:xmpp:sm:3'/>")
    }

    private func handle(_ element: DuckoXMPP.XMLElement) {
        if element.name == "message" { messages.append(element) }
        switch element.name {
        case "enable":
            handledStanzas = 0
            send("<enabled xmlns='urn:xmpp:sm:3'/>")
        case "r":
            if acknowledgement == .answered { send("<a xmlns='urn:xmpp:sm:3' h='\(handledStanzas)'/>") }
        case "iq", "message", "presence": handledStanzas += 1
        default: break
        }
        if element.name == "auth" {
            authenticated = true
            parser = XMPPStreamParser()
            send("<success xmlns='urn:ietf:params:xml:ns:xmpp-sasl'/>")
        } else if element.name == "iq", let id = element.attribute("id") {
            let iq = XMPPIQ(element: element)
            // The default answer to an addressed request comes from the JID it addressed, as a server's does.
            let from = element.attribute("to").map { " from='\($0)'" } ?? ""
            if element.child(named: "bind", namespace: XMPPNamespaces.bind) != nil {
                send("<iq type='result' id='\(id)'><bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'><jid>alice@example.com/fixture</jid></bind></iq>")
            } else if let reply = responder.reply(to: element, id: id) {
                send(reply)
            } else if iq.type == "set" {
                send("<iq type='result' id='\(id)'\(from)/>")
            } else if iq.type == "get" {
                send("<iq type='error' id='\(id)'\(from)><error type='cancel'><service-unavailable xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></error></iq>")
            }
        } else if element.name == "presence", element.attribute("type") == nil, let occupant = element.attribute("to"), occupant.contains("/") {
            joins.append(element)
            send("<presence from='\(occupant)'><x xmlns='http://jabber.org/protocol/muc#user'><item affiliation='none' role='participant'/><status code='110'/></x></presence>")
        }
    }

    private func send(_ text: String) {
        connection?.send(content: Data(text.utf8), completion: .contentProcessed { _ in })
    }

    func stop() {
        connection?.cancel(); listener?.cancel()
    }
}

/// Runs `body` against a `LoopbackXMPPServer` with `responder`, `mechanisms` and `acknowledgement`, in a throwaway
/// profile named after `profileName` that holds an account signing in to it. The server stops and the profile goes on
/// every exit.
@MainActor
func withLoopbackServer<Responder: LoopbackIQResponder, T>(
    responder: Responder,
    mechanisms: [String] = ["PLAIN"],
    acknowledgement: LoopbackAcknowledgement? = nil,
    profile profileName: String,
    _ body: (LoopbackXMPPServer<Responder>, ThrowawayProfile) async throws -> T
) async throws -> T {
    let server = LoopbackXMPPServer(responder: responder, mechanisms: mechanisms, acknowledgement: acknowledgement)
    let port = try await server.start()
    do {
        let profile = try ThrowawayProfile(named: profileName)
        defer { profile.remove() }
        try await profile.addLoopbackAccount(port: port)
        let result = try await body(server, profile)
        await server.stop()
        return result
    } catch {
        await server.stop()
        throw error
    }
}

extension ThrowawayProfile {
    /// Saves an account that signs in to a `LoopbackXMPPServer` on `port`.
    func addLoopbackAccount(port: UInt16) async throws {
        let store = try makeStore()
        let account = try Account(id: UUID(), jid: #require(BareJID.parse("alice@example.com")), isEnabled: true, connectOnLaunch: false, host: "127.0.0.1", port: Int(port), requireTLS: false, allowsPLAIN: true, createdAt: Date())
        try await store.saveAccount(account)
        FileCredentialStore(fileURL: directory.appending(path: "credentials.json")).savePassword("local-fixture", for: account.jid.description)
    }
}
