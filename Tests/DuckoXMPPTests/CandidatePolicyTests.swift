import Testing
@testable import DuckoXMPP

/// What leaves the device under the relay-only policy, whichever way the engine's SDP names an address.
struct CandidatePolicyTests {
    private static let relay = "candidate:842163049 1 udp 41885695 198.51.100.200 61000 typ relay raddr 203.0.113.77 rport 40001 generation 0 network-id 1"
    /// The user's own addresses, all of them put into `offer`.
    private static let ownAddresses = ["203.0.113.77", "203.0.113.78", "203.0.113.79", "10.1.2.3", "2001:db8:1::5", "4f2c1a90.local", "host.example"]

    /// An engine's description that names the user's addresses in every line that can carry one.
    private static func sdp(_ fixture: String) throws -> String {
        let candidates = [
            "candidate:1 1 udp 2122260223 10.1.2.3 50001 typ host generation 0 network-id 1",
            "candidate:2 1 udp 2122260222 2001:db8:1::5 50002 typ host generation 0 network-id 2",
            "candidate:3 1 udp 1686052607 203.0.113.77 40001 typ srflx raddr 10.1.2.3 rport 50001 generation 0 network-id 1",
            "candidate:4 1 udp 1686052606 203.0.113.78 40002 typ prflx raddr 10.1.2.3 rport 50001 generation 0",
            "candidate:5 1 udp 2122260221 4f2c1a90.local 50003 typ host generation 0",
            "candidate:6 1 udp 41885694 host.example 61001 typ relay raddr 203.0.113.77 rport 40001 generation 0",
            relay
        ].map { "a=\($0)\r\n" }.joined()
        return try CallFixtures.sdp(fixture)
            .replacing("127.0.0.1", with: "203.0.113.79")
            .replacing("c=IN IP4 192.0.2.1", with: "c=IN IP4 203.0.113.77")
            .replacing("a=rtcp:9 IN IP4 0.0.0.0", with: "a=rtcp:40001 IN IP4 203.0.113.78")
            .replacing("a=ice-ufrag:", with: candidates + "a=ice-ufrag:")
    }

    private static func offer(_ fixture: String = "engine-video-offer") throws -> JingleCallDescription {
        try JingleCallDescription(offer: sdp(fixture), author: .initiator)
    }

    enum Stanza: CaseIterable {
        case offer, answer, addedContent, restart, laterCandidate

        func elements(under policy: JingleCandidatePolicy) throws -> [XMLElement] {
            let offer = try CandidatePolicyTests.offer()
            switch self {
            case .offer:
                return try offer.elements(under: policy)
            case .answer:
                return try JingleCallDescription(answer: sdp("engine-video-answer"), to: offer).elements(under: policy)
            case .addedContent:
                return try JingleCallDescription(author: .initiator, contents: [offer.contents[1]], bundle: offer.bundle).elements(under: policy)
            case .restart:
                return try CandidatePolicyTests.offer("engine-restart-offer").contents.compactMap {
                    JingleTransportUpdate(for: $0, candidates: $0.transport.candidates).element(under: policy)
                }
            case .laterCandidate:
                let candidate = try #require(JingleICECandidate(sdp: relay))
                return [JingleTransportUpdate(for: offer.contents[0], candidates: [candidate]).element(under: policy)].compactMap(\.self)
            }
        }
    }

    @Test(arguments: Stanza.allCases)
    func `relay only sends the relay's address and none of the user's`(stanza: Stanza) throws {
        let sent = try stanza.elements(under: .relayOnly).map(\.xmlString).joined()

        #expect(sent.contains("ip=\"198.51.100.200\""))
        for address in Self.ownAddresses + ["192.0.2.", "2001:db8:", "rel-addr", "rel-port"] {
            #expect(!sent.contains(address))
        }
    }

    @Test func `a direct call sends every numeric address with its related one`() throws {
        let sent = try Self.offer("engine-audio-offer").elements(under: .all).map(\.xmlString).joined()

        for address in ["10.1.2.3", "2001:db8:1::5", "203.0.113.77", "203.0.113.78", "198.51.100.200"] {
            #expect(sent.contains("ip=\"\(address)\""))
        }
        #expect(sent.contains("rel-addr=\"203.0.113.77\" rel-port=\"40001\""))
        #expect(!sent.contains(".local"))
    }

    /// A transport without candidates announces new credentials, so sending one for a hidden candidate would make the peer
    /// restart ICE.
    @Test func `a hidden candidate sends nothing, while a restart is still announced`() throws {
        let content = try #require(try Self.offer().contents.first)
        let host = try #require(JingleICECandidate(sdp: "candidate:1 1 udp 2122260223 10.1.2.3 50001 typ host generation 0"))

        let hidden = JingleTransportUpdate(for: content, candidates: [host]).element(under: .relayOnly)
        let restart = try #require(JingleTransportUpdate(for: content, candidates: []).element(under: .relayOnly))

        #expect(hidden == nil)
        let transport = try #require(restart.child(named: "transport"))
        #expect(transport.attribute("ufrag") == content.transport.credentials?.ufrag)
        #expect(transport.children.isEmpty)
    }
}
