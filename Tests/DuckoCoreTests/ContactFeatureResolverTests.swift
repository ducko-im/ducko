import Testing
@testable import DuckoCore
@testable import DuckoXMPP

@MainActor
struct ContactFeatureResolverTests {
    struct SessionChoice {
        /// The contact's online sessions, in the order the contact shows them.
        let online: [String]
        let capable: [String]
        let locked: String?
        let expected: String?
    }

    @Test(arguments: [
        // The session the contact last wrote from wins when it takes direct transfers.
        SessionChoice(online: ["phone", "laptop"], capable: ["phone", "laptop"], locked: "laptop", expected: "laptop"),
        // One that does not is passed over for the first shown session that does.
        SessionChoice(online: ["phone", "laptop"], capable: ["phone"], locked: "laptop", expected: "phone"),
        SessionChoice(online: ["phone", "laptop", "tablet"], capable: ["laptop", "tablet"], locked: nil, expected: "laptop"),
        SessionChoice(online: ["phone", "laptop"], capable: [], locked: "phone", expected: nil),
        SessionChoice(online: [], capable: [], locked: nil, expected: nil)
    ])
    func `A direct send goes to the session last written from, else the first shown one that takes it`(choice: SessionChoice) throws {
        let contact = try #require(BareJID.parse("friend@example.com"))
        let sessions = choice.online.compactMap { FullJID(bareJID: contact, resourcePart: $0) }

        let chosen = ContactFeatureResolver.chooseSession(among: sessions, lockedResource: choice.locked) {
            choice.capable.contains($0.resourcePart)
        }

        #expect(chosen?.resourcePart == choice.expected)
    }

    @Test(arguments: [
        (["urn:xmpp:jingle:apps:rtp:audio", "urn:xmpp:jingle:transports:ice-udp:1", "urn:xmpp:jingle:apps:dtls:0", "urn:xmpp:jingle:apps:rtp:video"], true),
        (["urn:xmpp:jingle:transports:ice-udp:1", "urn:xmpp:jingle:apps:dtls:0", "urn:xmpp:jingle:apps:rtp:video"], false),
        (["urn:xmpp:jingle:apps:rtp:audio", "urn:xmpp:jingle:apps:dtls:0"], false),
        (["urn:xmpp:jingle:apps:rtp:audio", "urn:xmpp:jingle:transports:ice-udp:1"], false)
    ] as [(Set<String>, Bool)])
    func `a device takes calls with audio, ICE and DTLS together`(features: Set<String>, takesCalls: Bool) {
        #expect(ContactFeatureResolver.takesCalls(features) == takesCalls)
    }
}
