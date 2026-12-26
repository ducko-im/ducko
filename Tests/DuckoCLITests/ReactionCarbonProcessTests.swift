import Darwin
import DuckoXMPP
import Testing
@testable import DuckoCLI

/// Copies to this session what another device of the account received and sent, once the session asks for carbons
/// (XEP-0280): clear reactions, with and without a fallback body, and then an ordinary message each way.
private struct ReactionCarbons: LoopbackIQResponder {
    func reply(to element: DuckoXMPP.XMLElement, id: String) -> String? {
        guard element.child(named: "enable", namespace: XMPPNamespaces.carbons) != nil else { return EmptyRoster().reply(to: element, id: id) }
        let reactions = "<reactions xmlns='\(XMPPNamespaces.reactions)' id='m1'><reaction>👍</reaction></reactions>"
        let fallback = "<body>fallback text</body><fallback xmlns='\(XMPPNamespaces.fallbackIndication)' for='\(XMPPNamespaces.reactions)'/>"
        return "<iq type='result' id='\(id)'/>"
            + carbon("received", reactions) + carbon("received", reactions + fallback)
            + carbon("sent", reactions) + carbon("sent", reactions + fallback)
            + carbon("received", "<body>to me</body>") + carbon("sent", "<body>from me</body>")
    }

    private func carbon(_ direction: String, _ content: String) -> String {
        let addresses = direction == "sent" ? "from='alice@example.com/phone' to='bob@example.com'" : "from='bob@example.com/phone' to='alice@example.com'"
        return "<message from='alice@example.com' to='alice@example.com/fixture'><\(direction) xmlns='\(XMPPNamespaces.carbons)'>"
            + "<forwarded xmlns='\(XMPPNamespaces.forward)'><message xmlns='jabber:client' type='chat' \(addresses)>\(content)</message></forwarded>"
            + "</\(direction)></message>"
    }
}

@MainActor
struct ReactionCarbonProcessTests {
    @Test func `the REPL neither prints nor rings for carbons of reactions, and does both for those of messages`() async throws {
        try await withLoopbackServer(responder: ReactionCarbons(), profile: "reaction-carbons") { _, profile in
            let run = try await profile.run(
                ["interactive", "--output", "plain"], input: "", until: "from me [carbon]", atMarker: { _ in }, thenSignals: [SIGTERM]
            )

            #expect(run.output.contains("<- bob@example.com: to me [carbon]"), Comment(rawValue: run.output))
            #expect(run.output.components(separatedBy: "[carbon]").count == 3, Comment(rawValue: run.output))
            #expect(!run.output.contains("fallback text") && !run.output.contains("👍"), Comment(rawValue: run.output))
            #expect(run.output.count { $0 == "\u{07}" } == 2, Comment(rawValue: run.output))
        }
    }
}
