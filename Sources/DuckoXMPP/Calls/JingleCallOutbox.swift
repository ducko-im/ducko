/// The call stanzas an account has not handed to a connection yet, in the order in which they are to be sent.
///
/// A stanza leaves the list when a client accepted it. From then on stream management repeats it on a resume, so this list
/// must not. A stanza on offer to a client can still go either way, so it stays in its place until that is known.
struct JingleCallOutbox {
    /// What a stanza is for, which decides whether it still has a point once its call ended.
    enum Kind {
        case propose
        case offer
        /// Any other step of a call that goes on: `ringing`, `proceed`, and every Jingle request but the first and last.
        case progress
        case terminate
        /// A `reject`, `retract` or `finish`.
        case farewell
        /// The answer to a peer's request, which every request gets, also when its call is over.
        case reply
    }

    struct Entry: Identifiable {
        let id: UInt64
        let callID: String
        let kind: Kind
        let stanza: XMLElement
        /// Whether its call ended while the stanza was on offer.
        fileprivate(set) var isPointless = false

        fileprivate var isPointlessOnceEnded: Bool {
            switch kind {
            case .propose, .offer, .progress: true
            case .terminate, .farewell, .reply: false
            }
        }
    }

    private struct SentFarewell {
        let entry: Entry
        var sentAt: ContinuousClock.Instant
    }

    /// How long before the loss of a connection a farewell may have been sent and still count as possibly lost.
    let farewellMemory: Duration
    private var entries: [Entry] = []
    private var nextID: UInt64 = 0
    private var offeredID: Entry.ID?
    private var sentFarewells: [SentFarewell] = []

    init(farewellMemory: Duration) {
        self.farewellMemory = farewellMemory
    }

    var isEmpty: Bool {
        entries.isEmpty
    }

    mutating func append(_ stanza: XMLElement, kind: Kind, callID: String) {
        nextID += 1
        entries.append(Entry(id: nextID, callID: callID, kind: kind, stanza: stanza))
    }

    // MARK: - Handing Over

    /// The next stanza to offer to a client, or `nil` when there is none or another client has one on offer.
    mutating func offerNext() -> Entry? {
        guard offeredID == nil, let next = entries.first else { return nil }
        offeredID = next.id
        return next
    }

    /// Takes the stanza `entry` off the list, which a client accepted at `now`.
    mutating func accepted(_ entry: Entry, at now: ContinuousClock.Instant) {
        settleOffer(of: entry)
        entries.removeAll { $0.id == entry.id }
        guard entry.kind == .farewell else { return }
        sentFarewells.removeAll { now - $0.sentAt > farewellMemory }
        sentFarewells.append(SentFarewell(entry: entry, sentAt: now))
    }

    /// Leaves the stanza `entry` for the next client when the one it was offered to did not accept it. Returns whether that
    /// was so.
    mutating func refusedUnlessAccepted(_ entry: Entry) -> Bool {
        guard offeredID == entry.id else { return false }
        settleOffer(of: entry)
        if entries.contains(where: { $0.id == entry.id && $0.isPointless }) { endCall(entry.callID) }
        return true
    }

    private mutating func settleOffer(of entry: Entry) {
        if offeredID == entry.id { offeredID = nil }
    }

    // MARK: - Ending a Call

    /// Drops what the call `callID` had yet to send and nobody needs any more. When the peer never got the proposal, it
    /// needs no goodbye either. When it answered the call but never got the offer, a `retract` tells it so, since a
    /// session-terminate would name a session it does not know.
    mutating func endCall(_ callID: String) {
        var dropped: [Kind] = []
        entries.removeAll { entry in
            guard entry.callID == callID, entry.isPointlessOnceEnded, entry.id != offeredID else { return false }
            dropped.append(entry.kind)
            return true
        }
        if let index = entries.firstIndex(where: { $0.id == offeredID && $0.callID == callID && $0.isPointlessOnceEnded }) {
            entries[index].isPointless = true
        }
        if dropped.contains(.propose) {
            entries.removeAll { $0.callID == callID && ($0.kind == .terminate || $0.kind == .farewell) }
        } else if dropped.contains(.offer), let index = entries.firstIndex(where: { $0.callID == callID && $0.kind == .terminate }),
                  let peer = entries[index].stanza.attribute("to").flatMap(JID.parse) {
            let retract = CallMessage(id: callID, action: .retract(CallEndReason(.cancel)))
            let stanza = retract.message(to: peer, stanzaID: XMPPClient.makeStanzaID()).element
            entries[index] = Entry(id: entries[index].id, callID: callID, kind: .farewell, stanza: stanza)
        }
    }

    // MARK: - Reconnecting

    /// Counts the farewells that may have been lost with the connection at `lostAt` as sent at `now`, when stream
    /// management repeats them.
    mutating func resumeSession(lostAt: ContinuousClock.Instant, now: ContinuousClock.Instant) {
        sentFarewells = possiblyLost(at: lostAt).map { SentFarewell(entry: $0, sentAt: now) }
    }

    /// Keeps the call messages for a new session, which knows none of the Jingle sessions. The farewells that may have been lost
    /// with the connection at `lostAt` go before them, since stream management forgot those. Whoever got one already ignores its
    /// repetition.
    mutating func startSession(lostAt: ContinuousClock.Instant) {
        entries.removeAll { $0.stanza.name == "iq" }
        entries.insert(contentsOf: possiblyLost(at: lostAt), at: 0)
        sentFarewells = []
    }

    private func possiblyLost(at lostAt: ContinuousClock.Instant) -> [Entry] {
        sentFarewells.filter { lostAt - $0.sentAt <= farewellMemory }.map(\.entry)
    }
}
