import DuckoCore
import DuckoXMPP
import Foundation
import Testing

/// What `ducko history --server` shows of an account's archive, which the catch-up at sign-in reads at the same time.
@MainActor
struct ServerHistoryProcessTests {
    @Test func `the newest messages show without a gap, whether the catch-up or the request stored them`() async throws {
        // The request's page holds only the newest of bob's messages, and the catch-up's first one only the oldest.
        let archive = [Self.entry("bob", "03-01T10:00:00", "old")]
            + (0 ..< 50).map { Self.entry("carol", "03-02T10:00:00", "from carol \($0)") }
            + [Self.entry("bob", "03-03T10:00:00", "middle")]
            + Self.receipts(49, at: "03-04T10:00:00")
            + [Self.entry("bob", "03-05T10:00:00", "new")]

        let shown = try await Self.history(
            in: archive, lastStored: ["carol@example.com": "02-28T10:00:00"], arguments: ["--limit", "2"], sendsChatPageDuringCatchUp: true
        )

        #expect(shown == ["middle", "new"])
    }

    @Test func `as many messages show as were asked for, though most entries hold no text`() async throws {
        let archive = [Self.entry("bob", "03-01T10:00:00", "older"), Self.entry("bob", "03-01T11:00:00", "first")]
            + Self.receipts(50, at: "03-02T10:00:00")
            + [Self.entry("bob", "03-03T10:00:00", "second")]
            + Self.receipts(10, at: "03-04T10:00:00")

        let shown = try await Self.history(in: archive, lastStored: ["carol@example.com": "03-05T10:00:00"], arguments: ["--limit", "2"])

        #expect(shown == ["first", "second"])
    }

    @Test func `the newest messages before the date show, without the one at that date`() async throws {
        let archive = [
            Self.entry("bob", "03-01T09:00:00", "earliest"),
            Self.entry("bob", "03-01T10:00:00", "earlier"),
            Self.entry("bob", "03-01T12:00:00", "at the date"),
            Self.entry("bob", "03-01T13:00:00", "later")
        ]

        let shown = try await Self.history(
            in: archive, lastStored: ["bob@example.com": "03-01T13:00:00"], arguments: ["--limit", "1", "--before", "2026-03-01T12:00:00Z"]
        )

        #expect(shown == ["earlier"])
    }

    private static func entry(_ sender: String, _ time: String, _ body: String?) -> ArchiveServer.Entry {
        ArchiveServer.Entry(from: "\(sender)@example.com", time: time, body: body)
    }

    private static func receipts(_ count: Int, at time: String) -> [ArchiveServer.Entry] {
        Array(repeating: entry("bob", time, nil), count: count)
    }

    /// The messages that `ducko history bob@example.com --server` prints. The account's chats hold no message, but
    /// those in `lastStored` say that they were last written in at the given times. The catch-up reads on from the
    /// latest one.
    private static func history(
        in archive: [ArchiveServer.Entry], lastStored: [String: String], arguments: [String], sendsChatPageDuringCatchUp: Bool = false
    ) async throws -> [String] {
        let server = ArchiveServer(entries: archive, sendsChatPageDuringCatchUp: sendsChatPageDuringCatchUp)
        return try await withLoopbackServer(responder: server, profile: "server-history") { _, profile in
            let store = try profile.makeStore()
            let account = try #require(try await store.fetchAccounts().first)
            for (jid, time) in lastStored {
                let lastMessageDate = try #require(Date(xmppTimestamp: ArchiveServer.stamp(time)))
                try await store.upsertConversation(Conversation(
                    id: UUID(), accountID: account.id, jid: #require(BareJID.parse(jid)), type: .chat, isMuted: false,
                    lastMessageDate: lastMessageDate, unreadCount: 0, createdAt: Date()
                ))
            }
            let run = try await profile.run(["history", "bob@example.com", "--server", "--output", "json"] + arguments)
            #expect(run.reason == .exit && run.exitCode == 0, Comment(rawValue: run.output + run.errors))
            return try jsonRecords(run.output).compactMap { $0["type"] == "message" ? $0["body"] : nil }
        }
    }
}

/// Keeps `entries`, oldest first, as the account's archive (XEP-0313) and answers a roster get with an empty roster.
private struct ArchiveServer: LoopbackIQResponder {
    struct Entry {
        let from: String
        /// The month, the day, and the time in 2026.
        let time: String
        /// Nil for a message without a text, such as a receipt.
        let body: String?
    }

    let entries: [Entry]
    /// Sends a chat's own messages once the catch-up stored its first page, and the catch-up's second page right after them.
    let sendsChatPageDuringCatchUp: Bool
    /// The answer to whichever was asked for first, a chat's messages or the catch-up's second page, held until the
    /// other is asked for.
    private var heldPage: String?
    private var wereBothAskedFor = false

    init(entries: [Entry], sendsChatPageDuringCatchUp: Bool) {
        self.entries = entries
        self.sendsChatPageDuringCatchUp = sendsChatPageDuringCatchUp
    }

    static func stamp(_ time: String) -> String {
        "2026-\(time)Z"
    }

    mutating func reply(to element: DuckoXMPP.XMLElement, id: String) -> String? {
        if element.child(named: "query", namespace: XMPPNamespaces.discoInfo) != nil, element.attribute("to") == "alice@example.com" {
            return "<iq type='result' id='\(id)'><query xmlns='\(XMPPNamespaces.discoInfo)'><feature var='\(XMPPNamespaces.mam)'/></query></iq>"
        }
        guard let query = element.child(named: "query", namespace: XMPPNamespaces.mam) else { return EmptyRoster().reply(to: element, id: id) }
        let page = page(for: query, id: id)
        let isChatPage = Self.filter("with", of: query) != nil
        let isCatchUpGoingOn = query.child(named: "set")?.childText(named: "after") != nil
        guard sendsChatPageDuringCatchUp, !wereBothAskedFor, isChatPage || isCatchUpGoingOn else { return page }
        guard let held = heldPage else {
            heldPage = page
            return ""
        }
        wereBothAskedFor = true
        return isChatPage ? page + held : held + page
    }

    /// The page that `query` asks for. An entry's id is its position.
    private func page(for query: DuckoXMPP.XMLElement, id: String) -> String {
        let set = query.child(named: "set")
        let (with, start, end) = (Self.filter("with", of: query), Self.filter("start", of: query), Self.filter("end", of: query))
        let after = set?.childText(named: "after").flatMap(Int.init) ?? -1
        let before = set?.childText(named: "before").flatMap(Int.init) ?? entries.count
        // Both ends of the time range belong to it.
        let matches = entries.indices.filter { index in
            let stamp = Self.stamp(entries[index].time)
            return (after + 1 ..< before).contains(index) && with.map { $0 == entries[index].from } ?? true
                && start.map { stamp >= $0 } ?? true && end.map { stamp <= $0 } ?? true
        }
        let limit = set?.childText(named: "max").flatMap(Int.init) ?? 50
        let page = set?.child(named: "before") == nil ? matches.prefix(limit) : matches.suffix(limit)
        let ends = page.first.flatMap { first in page.last.map { "<first>\(first)</first><last>\($0)</last>" } } ?? ""
        return page.map { index in
            let body = entries[index].body.map { "<body>\($0)</body>" } ?? "<received xmlns='urn:xmpp:receipts' id='r'/>"
            return "<message><result xmlns='\(XMPPNamespaces.mam)' queryid='\(query.attribute("queryid") ?? "")' id='\(index)'>"
                + "<forwarded xmlns='urn:xmpp:forward:0'><delay xmlns='urn:xmpp:delay' stamp='\(Self.stamp(entries[index].time))'/>"
                + "<message from='\(entries[index].from)/phone' to='alice@example.com' type='chat' id='m\(index)'>\(body)</message>"
                + "</forwarded></result></message>"
        }.joined()
            + "<iq type='result' id='\(id)'><fin xmlns='\(XMPPNamespaces.mam)' complete='\(page.count == matches.count)'>"
            + "<set xmlns='\(XMPPNamespaces.rsm)'>\(ends)</set></fin></iq>"
    }

    private static func filter(_ name: String, of query: DuckoXMPP.XMLElement) -> String? {
        query.child(named: "x")?.children(named: "field").first { $0.attribute("var") == name }?.childText(named: "value")
    }
}
