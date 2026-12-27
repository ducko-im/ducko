import DuckoXMPP
import Foundation
import Testing

/// Signs in to a server that offers the XEP-0480 upgrade to SCRAM-SHA-256 while the account holds only SCRAM-SHA-1. It
/// stays outside `DuckoIntegrationTests`, whose gate and serialization cover the accounts of another server. It drives
/// bare clients, one test at a time, so nothing else touches this account.
@Suite(.serialized, .enabled(if: TestCredentials.isSASLUpgradeTestingEnabled, TestCredentials.skipReason("The DUCKO_TEST_SASL_UPGRADE_* values")))
struct SASLUpgradeTests {
    @Test func `A SCRAM-SHA-1 account is upgraded, and signs in with SCRAM-SHA-256 next`() async throws {
        // Makes the server offer the upgrade again.
        try await ShellCommand.run(TestCredentials.saslUpgradeResetCommand)

        // Before the upgrade the server offers only SCRAM-SHA-1, so this sign-in uses it and asks for the upgrade.
        #expect(try await Self.signIn() == "SCRAM-SHA-1-PLUS")
        // The server offers SCRAM-SHA-256 once it holds the credential that the first sign-in's hash created.
        #expect(try await Self.signIn() == "SCRAM-SHA-256-PLUS")
    }

    /// This server's software differs from that of the other suites' servers, so an ordinary send is checked here too.
    @Test func `A message sent on a live connection is acknowledged`() async throws {
        let credential = TestCredentials.saslUpgrade
        let jid = try #require(BareJID.parse(credential.jid))
        let username = try #require(jid.localPart)
        let port = try #require(TestCredentials.saslUpgradePort)
        let sm = StreamManagementModule(), chat = ChatModule()
        var builder = XMPPClientBuilder(domain: jid.domainPart, username: username, password: credential.password)
        builder.withInterceptor(sm)
        builder.withModule(sm)
        builder.withModule(chat)
        let client = await builder.build()
        do {
            try await client.connect(host: jid.domainPart, port: port)
            try await chat.sendMessage(to: .bare(jid), body: "Hello", id: "acknowledged-1")
            let acknowledgedID = try await TestHarness.waitForRawEvent(in: client.events, timeout: TestTimeout.event) { event -> String? in
                if case let .messageAcknowledged(messageID) = event { return messageID }
                return nil
            }
            #expect(acknowledgedID == "acknowledged-1")
        } catch {
            await client.disconnect()
            throw error
        }
        await client.disconnect()
    }

    /// Signs in with a new client and returns the SCRAM mechanism whose server signature it verified. A client cannot
    /// connect again after `disconnect`, so each sign-in gets its own.
    private static func signIn() async throws -> String? {
        let credential = TestCredentials.saslUpgrade
        let jid = try #require(BareJID.parse(credential.jid))
        let username = try #require(jid.localPart)
        let port = try #require(TestCredentials.saslUpgradePort)
        let client = XMPPClient(domain: jid.domainPart, credentials: .init(username: username, password: credential.password))
        do {
            try await client.connect(host: jid.domainPart, port: port)
        } catch {
            await client.disconnect()
            throw error
        }
        let mechanism = client.verifiedSCRAMMechanism
        await client.disconnect()
        return mechanism
    }
}
