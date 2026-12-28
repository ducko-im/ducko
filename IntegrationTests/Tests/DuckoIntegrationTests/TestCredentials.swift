import DuckoXMPP
import Foundation
import Testing

/// XMPP test account credentials sourced from environment variables.
///
/// `vm.sh itest` runs the suites in the Lume VM against its test fixture and exports the fixture's values from
/// `Skills/lume-vm/fixture/fixture.env`, including `DUCKO_TEST_FIXTURE=1`. Elsewhere, on first
/// access, this falls back to parsing `IntegrationTests/.env.test` (adjacent to this nested package's
/// `Package.swift`), for a run against a server the developer hosts. Existing environment variables always win.
///
/// Integration tests skip cleanly when these are unset (`isAvailable == false`),
/// so the test target builds and runs in CI without requiring secrets.
///
/// `vm.sh itest --server openfire` adds `Skills/lume-vm/fixture/openfire.env` on top of fixture.env for the fixture's
/// Openfire. Through the keys below, it describes what that server lacks or gets wrong. It also blanks the keys of the
/// suites only Prosody and ejabberd serve, so those skip.
///
/// ## Test account preconditions
///
/// The fixture's reset recreates the baseline below before every `vm.sh itest`. A server the developer hosts gets no
/// reset, so it must hold the same baseline. Tests fail fast via `#require` when the baseline is missing — they do
/// not silently skip.
///
/// - **Mutual roster subscription between alice ↔ bob and alice ↔ carol.**
///   Required so PEP+ avatar-metadata notifications flow across accounts
///   (`AvatarTests`). Recommended for any future test that needs PEP fan-out.
/// - **Pre-published vCard on alice.** Required by `ProfileTests`: the suite
///   round-trips an existing profile because `ProfileService` has no delete
///   API, so a "synthesize then restore" path would leak vCard state
///   server-side. `AvatarTests` publishes and restores each account's avatar
///   within the test body, so no avatar baseline is required.
/// - **Dave has no baseline subscription with any other account.** Required by
///   `RosterTests` subscription/denial mutation tests so alice↔bob and
///   alice↔carol baselines are never mutated.
/// - **One named, public, persistent room** at `DUCKO_TEST_PUBLIC_ROOM`, named `DUCKO_TEST_PUBLIC_ROOM_NAME`, for
///   the room-listing test.
enum TestCredentials {
    struct Credential {
        let jid: String
        let password: String
        let label: String
    }

    /// The test accounts' server: the domain of Alice's JID.
    static var testServerDomain: String {
        serverDomain(ofJID: env("DUCKO_TEST_ALICE_JID") ?? "")
    }

    /// The test server's MUC service, which tests create their ephemeral rooms on.
    static var mucService: String {
        mucService(ofJID: env("DUCKO_TEST_ALICE_JID") ?? "")
    }

    /// The domain of `jid`, empty when it is no JID.
    static func serverDomain(ofJID jid: String) -> String {
        JID.parse(jid)?.bareJID.domainPart ?? ""
    }

    /// Assumes the server names its MUC service `conference.<domain>`.
    static func mucService(ofJID jid: String) -> String {
        "conference.\(serverDomain(ofJID: jid))"
    }

    /// The skip reason of a suite whose gate is off. Off the VM fixture it says how to set what is missing. On the
    /// fixture, the server under test's env file leaves the key blank on purpose, as `openfire.env` does for what only
    /// Prosody and ejabberd offer.
    static func skipReason(_ missing: String) -> Comment {
        if isFixture {
            return Comment(rawValue: "\(missing) not set for the VM fixture's server under test")
        }
        return Comment(rawValue: "\(missing) not set: run the suites in the VM with zsh Skills/lume-vm/scripts/vm.sh itest, or set them in IntegrationTests/.env.test")
    }

    /// Baseline gate for the root integration suite — requires Alice, Bob, Carol.
    /// Dave is a newer addition; requiring him here would skip every existing
    /// integration test in environments that have only the three-account baseline.
    static var isAvailable: Bool {
        isSet("DUCKO_TEST_ALICE_JID")
            && isSet("DUCKO_TEST_ALICE_PASSWORD")
            && isSet("DUCKO_TEST_BOB_JID")
            && isSet("DUCKO_TEST_BOB_PASSWORD")
            && isSet("DUCKO_TEST_CAROL_JID")
            && isSet("DUCKO_TEST_CAROL_PASSWORD")
    }

    /// Narrower gate applied only to roster subscription/denial tests that
    /// depend on Dave's clean-roster baseline.
    static var isDaveAvailable: Bool {
        isSet("DUCKO_TEST_DAVE_JID")
            && isSet("DUCKO_TEST_DAVE_PASSWORD")
    }

    /// Opt-in gate for the destructive `account register`/`unregister`
    /// round-trip in `CLIAccountTests`. The fixture turns it on. Elsewhere, enable it only
    /// against a server whose XEP-0077 in-band registration is known-good.
    static var isRegistrationTestingEnabled: Bool {
        env("DUCKO_TEST_REGISTRATION") == "1"
    }

    /// Whether `vm.sh itest` runs the suites against the VM test fixture.
    static var isFixture: Bool {
        env("DUCKO_TEST_FIXTURE") == "1"
    }

    /// The port the test server takes client connections on.
    static var clientPort: UInt16 {
        env("DUCKO_TEST_CLIENT_PORT").flatMap { UInt16($0) } ?? 5222
    }

    /// Whether the test server's rooms offer XEP-0425 message moderation. Only `DUCKO_TEST_MUC_MODERATION=0` turns it
    /// off, so a server set up without the key keeps the moderation tests.
    static var isMUCModerationAvailable: Bool {
        env("DUCKO_TEST_MUC_MODERATION") != "0"
    }

    /// Whether the test server offers XEP-0363 HTTP file upload. Only `DUCKO_TEST_HTTP_UPLOAD=0` turns it off, so a
    /// server set up without the key keeps the upload tests.
    static var isHTTPUploadAvailable: Bool {
        env("DUCKO_TEST_HTTP_UPLOAD") != "0"
    }

    static let httpUploadUnavailable: Comment = "DUCKO_TEST_HTTP_UPLOAD=0: the test server offers no XEP-0363 HTTP file upload"

    /// Whether the test server offers subscription pre-approval (RFC 6121 §3.4). Only `DUCKO_TEST_PRE_APPROVAL=0` turns
    /// it off, so a server set up without the key keeps the pre-approval tests. With it off, they check that sharing
    /// your status before a contact asks is refused instead.
    static var isPreApprovalAvailable: Bool {
        env("DUCKO_TEST_PRE_APPROVAL") != "0"
    }

    /// A new address nobody has, from which the test server sends a message back as an error. It is an unknown account
    /// on the test server itself, unless `DUCKO_TEST_UNKNOWN_ACCOUNT_BOUNCE=0` says that the server drops such a message
    /// without a word. Then it is on a domain the server can't reach.
    static func makeUnreachableAddress() -> String {
        let domain = env("DUCKO_TEST_UNKNOWN_ACCOUNT_BOUNCE") == "0" ? "nowhere.\(testServerDomain)" : testServerDomain
        return "inttest-\(UUID().uuidString.prefix(8).lowercased())@\(domain)"
    }

    /// Whether the test server refuses a PEP publish to an existing node whose publish options name
    /// `pubsub#send_last_published_item`. The tests that hit it record the refusal as a known issue.
    static var isPEPRepublishPreconditionBroken: Bool {
        env("DUCKO_TEST_PEP_REPUBLISH_PRECONDITION_BROKEN") == "1"
    }

    /// Whether the test server's room archive stores a message under another id than the stanza-id it stamped on the
    /// live copy. Its tests record the duplicate this leaves after a catch-up as a known issue.
    static var isMUCArchiveIDMismatched: Bool {
        env("DUCKO_TEST_MUC_ARCHIVE_ID_MISMATCH") == "1"
    }

    /// Whether the test server archives no message without a body, whatever its store hint (XEP-0334) asks. The tests that
    /// read reactions from the archive record their absence as a known issue.
    static var isArchiveLimitedToBodies: Bool {
        env("DUCKO_TEST_ARCHIVE_LIMITED_TO_BODIES") == "1"
    }

    /// Gate for the room-listing test: a public room the test server lists.
    static var isPublicRoomAvailable: Bool {
        isSet("DUCKO_TEST_PUBLIC_ROOM") && isSet("DUCKO_TEST_PUBLIC_ROOM_NAME")
    }

    /// The JID and name of the test server's public, persistent room.
    static var publicRoom: (jid: String, name: String) {
        (env("DUCKO_TEST_PUBLIC_ROOM") ?? "", env("DUCKO_TEST_PUBLIC_ROOM_NAME") ?? "")
    }

    /// Gate for the tests that need a server whose TURN relay they can take away and bring back.
    static var isRelayAvailable: Bool {
        isSet("DUCKO_TEST_RELAY_COMMAND")
    }

    static let relayUnavailable = skipReason("DUCKO_TEST_RELAY_COMMAND")

    /// Gate for the tests that need two accounts on a server that offers no TURN relay. Neither account may be in the
    /// other's contacts.
    static var isServerWithoutRelayAvailable: Bool {
        isSet("DUCKO_TEST_ERIN_JID")
            && isSet("DUCKO_TEST_ERIN_PASSWORD")
            && isSet("DUCKO_TEST_FRANK_JID")
            && isSet("DUCKO_TEST_FRANK_PASSWORD")
            && noRelayPort != nil
    }

    static let serverWithoutRelayUnavailable = skipReason("Erin, Frank and DUCKO_TEST_NO_RELAY_PORT")

    /// Opt-in gate for `SASLUpgradeTests`, which needs an account on a server that offers the XEP-0480 upgrade to
    /// SCRAM-SHA-256, and a command that makes it offer the upgrade again.
    static var isSASLUpgradeTestingEnabled: Bool {
        isSet("DUCKO_TEST_SASL_UPGRADE_JID")
            && isSet("DUCKO_TEST_SASL_UPGRADE_PASSWORD")
            && isSet("DUCKO_TEST_SASL_UPGRADE_RESET_COMMAND")
            && saslUpgradePort != nil
    }

    /// Opt-in gate for `CLISSOTests`, which signs Alice and Bob in through the test server's OAuth provider. It changes
    /// stored credentials only in throwaway profiles, but it adds grants at the provider and revokes one.
    static var isSSOTestingEnabled: Bool {
        env("DUCKO_TEST_SSO") == "1"
            && isSet("DUCKO_TEST_ALICE_JID") && isSet("DUCKO_TEST_ALICE_PASSWORD")
            && isSet("DUCKO_TEST_BOB_JID") && isSet("DUCKO_TEST_BOB_PASSWORD")
    }

    /// High-entropy ephemeral username for the destructive registration
    /// round-trip, e.g. `ducko-it-3f2a1b9c1d2e`. Randomized so concurrent runs
    /// against the shared server do not collide; the test using it surfaces a
    /// conflict rather than silently reusing an existing account.
    static func ephemeralUsername() -> String {
        "ducko-it-" + UUID().uuidString.prefix(12).lowercased()
    }

    static var alice: Credential {
        credential(jidVar: "DUCKO_TEST_ALICE_JID", passwordVar: "DUCKO_TEST_ALICE_PASSWORD", label: "alice")
    }

    static var bob: Credential {
        credential(jidVar: "DUCKO_TEST_BOB_JID", passwordVar: "DUCKO_TEST_BOB_PASSWORD", label: "bob")
    }

    static var carol: Credential {
        credential(jidVar: "DUCKO_TEST_CAROL_JID", passwordVar: "DUCKO_TEST_CAROL_PASSWORD", label: "carol")
    }

    static var dave: Credential {
        credential(jidVar: "DUCKO_TEST_DAVE_JID", passwordVar: "DUCKO_TEST_DAVE_PASSWORD", label: "dave")
    }

    static var erin: Credential {
        credential(jidVar: "DUCKO_TEST_ERIN_JID", passwordVar: "DUCKO_TEST_ERIN_PASSWORD", label: "erin")
    }

    static var frank: Credential {
        credential(jidVar: "DUCKO_TEST_FRANK_JID", passwordVar: "DUCKO_TEST_FRANK_PASSWORD", label: "frank")
    }

    /// The client port of Erin's and Frank's server.
    static var noRelayPort: UInt16? {
        env("DUCKO_TEST_NO_RELAY_PORT").flatMap { UInt16($0) }
    }

    /// The shell command that, given `stop` or `start`, takes the test server's TURN relay away or brings it back. The
    /// server goes on offering it meanwhile.
    static var relayCommand: String {
        env("DUCKO_TEST_RELAY_COMMAND") ?? ""
    }

    static var saslUpgrade: Credential {
        credential(jidVar: "DUCKO_TEST_SASL_UPGRADE_JID", passwordVar: "DUCKO_TEST_SASL_UPGRADE_PASSWORD", label: "sasl-upgrade")
    }

    /// The client port of the `saslUpgrade` account's server.
    static var saslUpgradePort: UInt16? {
        env("DUCKO_TEST_SASL_UPGRADE_PORT").flatMap { UInt16($0) }
    }

    /// The shell command that removes the `saslUpgrade` account's SCRAM-SHA-256 credential, so its server offers
    /// the upgrade again.
    static var saslUpgradeResetCommand: String {
        env("DUCKO_TEST_SASL_UPGRADE_RESET_COMMAND") ?? ""
    }

    private static func credential(jidVar: String, passwordVar: String, label: String) -> Credential {
        Credential(jid: env(jidVar) ?? "", password: env(passwordVar) ?? "", label: label)
    }

    /// Whether `key` holds a non-empty value. A `.env.test` copied from the example leaves some keys empty, and their
    /// suites should skip rather than fail at sign-in.
    private static func isSet(_ key: String) -> Bool {
        !(env(key) ?? "").isEmpty
    }

    private static func env(_ key: String) -> String? {
        _ = loadEnvFileOnce
        return ProcessInfo.processInfo.environment[key]
    }

    private static let loadEnvFileOnce: Void = loadEnvFile()

    private static func loadEnvFile() {
        // A fixture run never falls back to a stray file naming another server's accounts.
        guard ProcessInfo.processInfo.environment["DUCKO_TEST_FIXTURE"] != "1" else { return }
        // TestCredentials.swift lives at:
        //   IntegrationTests/Tests/DuckoIntegrationTests/TestCredentials.swift
        // .env.test lives at:
        //   IntegrationTests/.env.test
        let envFile = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // DuckoIntegrationTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // IntegrationTests
            .appendingPathComponent(".env.test")

        guard let contents = try? String(contentsOf: envFile, encoding: .utf8) else { return }

        for rawLine in contents.split(separator: "\n", omittingEmptySubsequences: false) {
            var line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.hasPrefix("export ") {
                line = String(line.dropFirst("export ".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard let eq = line.firstIndex(of: "=") else { continue }

            let key = line[..<eq].trimmingCharacters(in: .whitespacesAndNewlines)
            var value = line[line.index(after: eq)...].trimmingCharacters(in: .whitespacesAndNewlines)
            if (value.hasPrefix("\"") && value.hasSuffix("\"") && value.count >= 2) ||
                (value.hasPrefix("'") && value.hasSuffix("'") && value.count >= 2) {
                value = String(value.dropFirst().dropLast())
            }

            if ProcessInfo.processInfo.environment[key] == nil {
                setenv(key, value, 1)
            }
        }
    }
}
