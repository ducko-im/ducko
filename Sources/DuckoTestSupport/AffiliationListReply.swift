/// A room's answer to an affiliation list query (XEP-0045 §9, §10) from `room`: the addresses `lists` holds for the
/// queried affiliation, or a stanza error with the condition `refusing` names for it. Nil for any other stanza.
public func affiliationListReply(
    to stanza: String, from room: String, lists: [String: [String]], refusing refused: [String: String] = [:]
) -> String? {
    guard stanza.hasPrefix("<iq"), stanza.contains("muc#admin"), let id = extractIQID(from: stanza),
          let affiliation = quotedValue(after: "affiliation=\"", in: stanza) else { return nil }
    let from = " from=\"\(room)\""
    if let condition = refused[affiliation] {
        let type = condition == "forbidden" ? "auth" : "cancel"
        return "<iq type=\"error\" id=\"\(id)\"\(from)><error type=\"\(type)\"><\(condition) xmlns=\"urn:ietf:params:xml:ns:xmpp-stanzas\"/></error></iq>"
    }
    let items = (lists[affiliation] ?? []).map { "<item affiliation=\"\(affiliation)\" jid=\"\($0)\"/>" }.joined()
    return "<iq type=\"result\" id=\"\(id)\"\(from)><query xmlns=\"http://jabber.org/protocol/muc#admin\">\(items)</query></iq>"
}

/// The text after the first `prefix` in `stanza`, up to the next quote.
public func quotedValue(after prefix: String, in stanza: String) -> String? {
    guard let start = stanza.range(of: prefix), let end = stanza[start.upperBound...].firstIndex(of: "\"") else { return nil }
    return String(stanza[start.upperBound ..< end])
}
