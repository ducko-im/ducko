import DuckoTestSupport
import DuckoXMPP
import struct os.OSAllocatedUnfairLock

/// How a scripted server answers one kind of request.
enum ScriptedAnswer: Sendable {
    case result
    case error
    /// A publish takes effect, but its answer is an error, so the client cannot tell that it did. A retraction answered
    /// this way does not take effect.
    case errorAfterApplying
    /// No answer, for the test to give or withhold.
    case none
}

func iqError(id: String, condition: String, type: String = "cancel", from: String? = nil) -> String {
    let sender = from.map { " from='\($0)'" } ?? ""
    return "<iq type='error' id='\(id)'\(sender)><error type='\(type)'><\(condition) xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></error></iq>"
}

/// The account's server as far as bookmarks go, kept across the transports it serves. It answers the account's own
/// disco#info with `ownInfo`, and keeps the bookmarks node's items. An items request gets every item it holds, or an
/// error of `fetchCondition` while it holds none. A request for the whole list gets an error of `listFetchCondition`
/// instead when that is set, and no answer unless `answersListFetch`. A publish is stored unless `publishAnswer`
/// refuses it, and is answered as that says. A retraction removes its item only when `retractAnswer` is `.result`, and
/// is answered as that says.
final class ScriptedBookmarkServer: Sendable {
    struct Script: Sendable {
        /// The content of the account's disco#info, or nil to refuse that query.
        var ownInfo: String?
        var fetchCondition = "item-not-found"
        var listFetchCondition: String?
        var answersListFetch = true
        var publishAnswer = ScriptedAnswer.result
        var retractAnswer = ScriptedAnswer.result
    }

    private let script: Script
    /// The stored `<item>` elements by item id.
    private let items: OSAllocatedUnfairLock<[String: String]>

    init(_ script: Script, items: [String] = []) {
        self.script = script
        self.items = OSAllocatedUnfairLock(initialState: Dictionary(items.compactMap { item in Self.itemID(of: item).map { ($0, item) } }) { $1 })
    }

    /// The stored item for `id`, as the server holds it now.
    func item(_ id: String) -> String? {
        items.withLock { $0[id] }
    }

    /// Stores `item` in place of the one with its id, as another of the account's clients publishing it would.
    func store(_ item: String) {
        guard let itemID = Self.itemID(of: item) else { return }
        items.withLock { $0[itemID] = item }
    }

    /// Removes the item `id`, as another of the account's clients retracting it would.
    func remove(_ id: String) {
        _ = items.withLock { $0.removeValue(forKey: id) }
    }

    func serve(on transport: MockTransport) async {
        await transport.autoReply { [self] stanza in answer(stanza) }
    }

    private func answer(_ stanza: String) -> String? {
        guard let id = extractIQID(from: stanza) else { return nil }
        if stanza.contains("disco#info"), stanza.contains("to=\"\(testJIDString)\"") {
            guard let ownInfo = script.ownInfo else { return iqError(id: id, condition: "internal-server-error", type: "wait") }
            return "<iq type='result' id='\(id)'><query xmlns='http://jabber.org/protocol/disco#info'>\(ownInfo)</query></iq>"
        }
        if stanza.contains("<publish ") {
            return publish(stanza, id: id)
        }
        if stanza.contains("<retract ") {
            return retract(stanza, id: id)
        }
        guard stanza.contains("<items ") else { return nil }
        let isListFetch = !stanza.contains("<item ")
        if isListFetch {
            guard script.answersListFetch else { return nil }
            if let condition = script.listFetchCondition { return iqError(id: id, condition: condition) }
        }
        let stored = items.withLock { $0.values.joined() }
        guard !stored.isEmpty else { return iqError(id: id, condition: script.fetchCondition) }
        return """
        <iq type='result' id='\(id)'>\
        <pubsub xmlns='http://jabber.org/protocol/pubsub'><items node='urn:xmpp:bookmarks:1'>\(stored)</items></pubsub>\
        </iq>
        """
    }

    private func publish(_ stanza: String, id: String) -> String? {
        // A publish answered late is stored on receipt, as a server does; only a refused one is not.
        if script.publishAnswer != .error, let item = Self.element("item", in: stanza), let itemID = Self.itemID(of: item) {
            items.withLock { $0[itemID] = item }
        }
        return reply(script.publishAnswer, id: id)
    }

    private func retract(_ stanza: String, id: String) -> String? {
        if script.retractAnswer == .result, let itemID = Self.itemID(of: stanza) {
            _ = items.withLock { $0.removeValue(forKey: itemID) }
        }
        return reply(script.retractAnswer, id: id)
    }

    private func reply(_ answer: ScriptedAnswer, id: String) -> String? {
        switch answer {
        case .result: "<iq type='result' id='\(id)'/>"
        case .error: iqError(id: id, condition: "item-not-found")
        case .errorAfterApplying: iqError(id: id, condition: "internal-server-error")
        case .none: nil
        }
    }

    /// The first `<name …>…</name>` element in `xml`.
    private static func element(_ name: String, in xml: String) -> String? {
        guard let start = xml.range(of: "<\(name) "), let end = xml.range(of: "</\(name)>", range: start.upperBound ..< xml.endIndex) else { return nil }
        return String(xml[start.lowerBound ..< end.upperBound])
    }

    /// The `id` attribute of the first `<item>` in `xml`, in either quote style.
    private static func itemID(of xml: String) -> String? {
        guard let tag = xml.range(of: "<item ") else { return nil }
        let attributes = xml[tag.upperBound...]
        for quote in ["\"", "'"] {
            guard let start = attributes.range(of: "id=\(quote)"),
                  let end = attributes[start.upperBound...].firstIndex(of: Character(quote)) else { continue }
            return String(attributes[start.upperBound ..< end])
        }
        return nil
    }
}
