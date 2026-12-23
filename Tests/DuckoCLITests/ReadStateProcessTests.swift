import DuckoXMPP
import struct os.OSAllocatedUnfairLock
import Testing

/// Keeps the PubSub requests a `LoopbackXMPPServer` got, on a server that offers private PEP storage.
private struct PEPServer: LoopbackIQResponder {
    let requests = OSAllocatedUnfairLock<[String]>(initialState: [])

    func reply(to element: DuckoXMPP.XMLElement, id: String) -> String? {
        if element.child(named: "pubsub") != nil {
            requests.withLock { $0.append(element.xmlString) }
            return nil
        }
        if element.child(named: "query", namespace: XMPPNamespaces.discoInfo) != nil, element.attribute("to") == "alice@example.com" {
            return "<iq type='result' id='\(id)'><query xmlns='http://jabber.org/protocol/disco#info'><identity category='pubsub' type='pep'/>"
                + "<feature var='http://jabber.org/protocol/pubsub#publish-options'/></query></iq>"
        }
        return EmptyRoster().reply(to: element, id: id)
    }
}

/// A command marks nothing as read, so it leaves what the user's devices share about that alone.
@MainActor
struct ReadStateProcessTests {
    @Test(arguments: [false, true])
    func `neither a one-shot command nor the REPL reads or writes the node of read positions`(interactive: Bool) async throws {
        let server = PEPServer()
        try await withLoopbackServer(responder: server, profile: "read-state") { _, profile in
            let run = if interactive {
                try await profile.run(["interactive", "--output", "plain"], input: "/bookmarks\nquit\n")
            } else {
                try await profile.run(["bookmarks", "list", "--output", "plain"])
            }
            #expect(run.exitCode == 0, Comment(rawValue: run.output + run.errors))
        }

        let requests = server.requests.withLock { $0 }
        // Armed: the session got as far as the bookmarks, which are read at the same point.
        #expect(requests.contains { $0.contains(XMPPNamespaces.bookmarks2) })
        #expect(!requests.contains { $0.contains(XMPPNamespaces.displayedSynchronization) })
    }
}
