import Testing

/// Top-level `enum` to opt out of the parent suite's `.enabled(if: TestCredentials.isAvailable)` trait, so the
/// derivation is checked without credentials.
enum TestCredentialsTests {
    struct ServerDerivation {
        @Test(arguments: [
            ("alice@ducko.test", "ducko.test", "conference.ducko.test"),
            ("alice@chat.example.org/phone", "chat.example.org", "conference.chat.example.org"),
            ("Alice@Chat.Example.ORG", "chat.example.org", "conference.chat.example.org")
        ])
        func `the test server and its MUC service follow Alice's JID`(jid: String, domain: String, muc: String) {
            #expect(TestCredentials.serverDomain(ofJID: jid) == domain)
            #expect(TestCredentials.mucService(ofJID: jid) == muc)
        }
    }
}
