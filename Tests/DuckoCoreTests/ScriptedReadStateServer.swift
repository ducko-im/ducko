import DuckoTestSupport
import struct os.OSAllocatedUnfairLock
@testable import DuckoXMPP

/// The account's server as far as read state goes, kept across the transports it serves: the private node of read
/// positions (XEP-0490), the account's archive (XEP-0313), and its features. It takes only a publish that keeps the node
/// private and its items stored. A request for anything else gets an error, so nothing waits for it.
final class ScriptedReadStateServer: Sendable {
    struct Script: Sendable {
        var isPEPPrivate = true
        /// Whether the node is answered at once. The answers to the ones it holds go out with `answerHeld(_:)`.
        var answersNode = true
        var nodeFails = false
        var rosterFails = false
        var answersArchive = true
        var archiveFails = false
        var answersPublish = true
        /// What the archive holds, oldest first, all returned to every query.
        var archive: [ArchiveEntry] = []
    }

    struct Published: Sendable, Equatable {
        let chat: String
        let stanzaID: String
    }

    enum Request: Sendable { case node, archive, publish }

    private struct State {
        var script: Script
        /// The stored positions by item id.
        var items: [String: DisplayedPosition]
        var published: [Published] = []
        var nodeRequests = 0
        var held: [(request: Request, answer: String)] = []
    }

    private let state: OSAllocatedUnfairLock<State>

    init(_ script: Script = Script(), positions: [DisplayedPosition] = []) {
        self.state = OSAllocatedUnfairLock(initialState: State(
            script: script, items: Dictionary(uniqueKeysWithValues: positions.map { ($0.chat.description, $0) })
        ))
    }

    var published: [Published] {
        state.withLock { $0.published }
    }

    /// The position stored for the chat with the item id `chat`.
    func position(of chat: String) -> DisplayedPosition? {
        state.withLock { $0.items[chat] }
    }

    var nodeRequests: Int {
        state.withLock { $0.nodeRequests }
    }

    func holds(_ request: Request) -> Bool {
        state.withLock { $0.held.contains { $0.request == request } }
    }

    func update(_ change: @Sendable (inout Script) -> Void) {
        state.withLock { change(&$0.script) }
    }

    func serve(on transport: MockTransport) async {
        await transport.autoReply { [self] stanza in answer(stanza) }
    }

    /// Sends the answers to the held requests of one kind, and answers the ones that follow at once.
    func answerHeld(_ request: Request, on transport: MockTransport) async {
        let answers = state.withLock { state in
            switch request {
            case .node: state.script.answersNode = true
            case .archive: state.script.answersArchive = true
            case .publish: state.script.answersPublish = true
            }
            defer { state.held.removeAll { $0.request == request } }
            return state.held.filter { $0.request == request }.map(\.answer)
        }
        for answer in answers {
            await transport.simulateReceive(answer)
        }
    }

    private func answer(_ stanza: String) -> String? {
        // The handshake answers the bind.
        guard stanza.hasPrefix("<iq"), !stanza.contains("<bind"), let id = extractIQID(from: stanza) else { return nil }
        return state.withLock { state in
            if stanza.contains("disco#info"), stanza.contains("to=\"\(testJIDString)\"") {
                let pep = state.script.isPEPPrivate ? privatePEPInfo : ""
                return "<iq type='result' id='\(id)'><query xmlns='http://jabber.org/protocol/disco#info'>\(pep)"
                    + "<feature var='urn:xmpp:mam:2'/><feature var='urn:xmpp:sid:0'/></query></iq>"
            }
            // The roster's answer starts catch-up.
            if stanza.contains("jabber:iq:roster") {
                guard !state.script.rosterFails else { return Self.error("internal-server-error", id: id) }
                return "<iq type='result' id='\(id)'><query xmlns='jabber:iq:roster' ver='empty'/></iq>"
            }
            if stanza.contains("urn:xmpp:mam:2") {
                let results = archiveAnswer(to: stanza, id: id, script: state.script)
                guard state.script.answersArchive else {
                    state.held.append((.archive, results))
                    return nil
                }
                return results
            }
            guard stanza.contains(XMPPNamespaces.displayedSynchronization) else { return Self.error("item-not-found", id: id) }
            return stanza.contains("<publish ") ? publishAnswer(to: stanza, id: id, in: &state) : nodeAnswer(id: id, in: &state)
        }
    }

    private func publishAnswer(to publish: String, id: String, in state: inout State) -> String? {
        guard Self.isPrivate(publish) else { return Self.error("not-acceptable", id: id) }
        store(publish, in: &state)
        let result = "<iq type='result' id='\(id)'/>"
        guard state.script.answersPublish else {
            state.held.append((.publish, result))
            return nil
        }
        return result
    }

    private func nodeAnswer(id: String, in state: inout State) -> String? {
        state.nodeRequests += 1
        guard !state.script.nodeFails else { return Self.error("internal-server-error", id: id) }
        let items = state.items.values.map { "<item id='\($0.chat)'>\($0.toXMLElement().xmlString)</item>" }.joined()
        let result = items.isEmpty ? Self.error("item-not-found", id: id) : """
        <iq type='result' id='\(id)'><pubsub xmlns='http://jabber.org/protocol/pubsub'>\
        <items node='\(XMPPNamespaces.displayedSynchronization)'>\(items)</items></pubsub></iq>
        """
        guard state.script.answersNode else {
            state.held.append((.node, result))
            return nil
        }
        return result
    }

    private func archiveAnswer(to query: String, id: String, script: Script) -> String {
        guard !script.archiveFails, let queryID = extractQueryID(from: query) else { return Self.error("service-unavailable", id: id) }
        return script.archive.map { $0.result(queryID: queryID) }.joined() + "<iq type='result' id='\(id)'><fin xmlns='urn:xmpp:mam:2' complete='true'/></iq>"
    }

    private func store(_ publish: String, in state: inout State) {
        let events = XMPPStreamParser().parse(Array((testServerStreamOpen + publish).utf8))
        for case let .stanzaReceived(element) in events {
            guard let item = element.child(named: "pubsub")?.child(named: "publish")?.child(named: "item"), let itemID = item.attribute("id"),
                  let payload = item.child(named: "displayed"), let position = DisplayedPosition.parse(itemID: itemID, payload: payload) else { continue }
            state.items[itemID] = position
            state.published.append(Published(chat: itemID, stanzaID: position.stanzaID))
        }
    }

    /// Whether the options of `publish` keep the node to the account and its items stored (XEP-0223).
    private static func isPrivate(_ publish: String) -> Bool {
        let events = XMPPStreamParser().parse(Array((testServerStreamOpen + publish).utf8))
        for case let .stanzaReceived(element) in events {
            let fields = element.child(named: "pubsub")?.child(named: "publish-options")?.child(named: "x")?.children(named: "field") ?? []
            func value(of name: String) -> String? {
                fields.first { $0.attribute("var") == name }?.child(named: "value")?.textContent
            }
            return value(of: "pubsub#access_model") == "whitelist" && value(of: "pubsub#persist_items") == "true"
        }
        return false
    }

    private static func error(_ condition: String, id: String) -> String {
        "<iq type='error' id='\(id)'><error type='cancel'><\(condition) xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></error></iq>"
    }
}
