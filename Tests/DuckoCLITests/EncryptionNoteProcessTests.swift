import Darwin
import DuckoCore
import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCLI
@testable import DuckoXMPP

/// Delivers `messages`, from bob, once the session asks for carbons (XEP-0280).
private struct MessagesFromBob: LoopbackIQResponder {
    let messages: [String]

    func reply(to element: DuckoXMPP.XMLElement, id: String) -> String? {
        guard element.child(named: "enable", namespace: XMPPNamespaces.carbons) != nil else { return EmptyRoster().reply(to: element, id: id) }
        return "<iq type='result' id='\(id)'/>" + messages.joined()
    }
}

/// What the built CLI says when bob's encrypted message switches encryption on in their chat.
@MainActor
struct EncryptionNoteProcessTests {
    private static let account = "alice@example.com"

    struct Command: Sendable, CustomTestStringConvertible {
        let arguments: [String]
        let printsNote: Bool

        var testDescription: String {
            arguments[0]
        }
    }

    private nonisolated static let commands = [
        Command(arguments: ["interactive"], printsNote: true), Command(arguments: ["presence", "away", "--for", "60s"], printsNote: false)
    ]

    @Test(arguments: commands)
    func `only the REPL prints the note that a contact switched encryption on`(command: Command) async throws {
        let identity = try OMEMOServerFixture.newKeys(of: 100)
        var bob = try LegacyOMEMOSender(identity: OMEMOIdentityKeyPair(), deviceID: 7, to: identity)
        let messages = try ["first", "second"].map { body in
            try "<message type='chat' id='\(body)' from='bob@example.com/phone' to='\(Self.account)/fixture'>\(bob.encrypted(body).xmlString)</message>"
        }
        try await withLoopbackServer(responder: MessagesFromBob(messages: messages), profile: "encryption-note") { _, profile in
            try await Self.store(identity, in: profile)

            // The chat's messages are handled in order, so the note about the first one stands before the second.
            let run = try await profile.run(
                command.arguments + ["--output", "plain"], input: "", until: "second", atMarker: { _ in }, thenSignals: [SIGTERM]
            )

            let output = Comment(rawValue: run.output + run.errors)
            let note = "-- Encryption enabled because bob@example.com sent an encrypted message\n"
            #expect(run.output.components(separatedBy: note).count == (command.printsNote ? 2 : 1), output)
            #expect(!run.errors.contains(note), output)
            #expect(try await profile.makeStore().fetchAllConversations().map(\.encryptionEnabled) == [true], output)
        }
    }

    /// Makes the CLI sign in to `profile` as the device `identity`.
    private static func store(_ identity: OMEMOModule.OMEMOIdentityData, in profile: ThrowawayProfile) async throws {
        let store = try profile.makeOMEMOStore()
        try await store.saveIdentity(OMEMOStoredIdentity(
            accountJID: account, deviceID: identity.deviceID, identityKeyData: Data(identity.identityKeyRaw), registrationID: 0
        ))
        try await store.savePreKeys(identity.preKeys.map {
            OMEMOStoredPreKey(accountJID: account, keyID: $0.keyID, keyData: Data($0.keyRaw), isUsed: false)
        })
        try await store.saveSignedPreKey(OMEMOStoredSignedPreKey(
            accountJID: account, keyID: identity.signedPreKeyID, keyData: Data(identity.signedPreKeyRaw),
            signature: Data(identity.signedPreKeySignature), timestamp: Date()
        ))
    }
}
