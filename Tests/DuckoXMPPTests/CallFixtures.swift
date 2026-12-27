import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoXMPP

/// Descriptions of audio and video calls, in `Fixtures/Calls`.
///
/// The `engine-` files are SDP that WebRTC M159 (stasel/WebRTC 159.0.0) wrote in a call between two connections of one
/// process. The `conversations-` and `dino-` files are stanzas as Ducko's server passed them on, recorded in calls with
/// Conversations 2.21.5 and Dino 0.5.1. Accounts and addresses in both are replaced by documentation ones.
enum CallFixtures {
    static func sdp(_ name: String) throws -> String {
        try contents(of: name, extension: "sdp")
    }

    /// The `<jingle/>` of a recorded stanza, parsed as a client's stream would deliver it.
    static func jingle(_ name: String) throws -> DuckoXMPP.XMLElement {
        try jingle(in: contents(of: name, extension: "xml"))
    }

    static func jingle(xml: String) throws -> DuckoXMPP.XMLElement {
        try jingle(in: "<iq type='set'>\(xml)</iq>")
    }

    private static func jingle(in xml: String) throws -> DuckoXMPP.XMLElement {
        try #require(stanza(xml).child(named: "jingle", namespace: XMPPNamespaces.jingle))
    }

    /// What a peer reads after `children` were sent to it in a `<jingle/>`.
    static func received(_ children: [DuckoXMPP.XMLElement]) throws -> DuckoXMPP.XMLElement {
        try jingle(xml: DuckoXMPP.XMLElement(name: "jingle", namespace: XMPPNamespaces.jingle, children: children.map(DuckoXMPP.XMLElement.Node.element)).xmlString)
    }

    private static func contents(of name: String, extension fileExtension: String) throws -> String {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: fileExtension, subdirectory: "Fixtures/Calls"))
        return try String(contentsOf: url, encoding: .utf8)
    }

    // MARK: - Built Contents

    static let fingerprintValue = Array(repeating: "AB", count: 32).joined(separator: ":")
    static let fingerprint = "<fingerprint xmlns='urn:xmpp:jingle:apps:dtls:0' hash='sha-256' setup='actpass'>\(fingerprintValue)</fingerprint>"
    static let opus = "<payload-type id='111' name='opus' clockrate='48000' channels='2'/>"

    /// A `<content/>` with a small description, whose parts a test replaces with what it is about.
    static func content(
        name: String = "0", media: String = "audio", description: String = opus, credentials: String = "ufrag='abcd' pwd='0123456789abcdefghijkl'",
        transport: String = fingerprint
    ) -> String {
        """
        <content creator='initiator' name='\(name)'>\
        <description xmlns='urn:xmpp:jingle:apps:rtp:1' media='\(media)'>\(description)</description>\
        <transport xmlns='urn:xmpp:jingle:transports:ice-udp:1' \(credentials)>\(transport)</transport>\
        </content>
        """
    }

    static func description(_ contents: String, author: JingleParty = .initiator) throws -> JingleCallDescription {
        try JingleCallDescription(from: jingle(xml: "<jingle xmlns='urn:xmpp:jingle:1'>\(contents)</jingle>"), author: author)
    }

    // MARK: - Calls

    static let relayCandidate = "candidate:2 1 udp 41885695 198.51.100.200 61000 typ relay raddr 203.0.113.77 rport 40001 generation 0"

    static func offer(_ name: String = "engine-audio-offer") throws -> JingleCallDescription {
        try JingleCallDescription(offer: sdp(name), author: .initiator)
    }

    static func candidates(_ line: String = JingleXML.hostCandidateLine) throws -> JingleTransportUpdate {
        try JingleTransportUpdate(for: #require(offer().contents.first), candidates: [#require(JingleICECandidate(sdp: line))])
    }

    /// New credentials without candidates, which restart ICE.
    static func restart() throws -> [JingleTransportUpdate] {
        try offer("engine-restart-offer").contents.map { JingleTransportUpdate(for: $0, candidates: []) }
    }
}

extension JingleCallSessions {
    /// Places the call `id` and offers its session to `peer`.
    func placeCall(_ id: String, with peer: FullJID = JingleInitiatorHarness.peer, policy: JingleCandidatePolicy = .all) throws {
        _ = propose([.audio], id: id, to: peer.bareJID)
        try startSession(id, with: peer, offering: CallFixtures.offer(), policy: policy)
    }
}

/// A short name for what a call's `stanza` says, such as `propose`, `session-initiate`, or `result` for a reply. `nil` for
/// anything that is not a call's.
func callStep(_ stanza: DuckoXMPP.XMLElement) -> String? {
    if let jingle = stanza.child(named: "jingle", namespace: XMPPNamespaces.jingle), stanza.attribute("type") == "set" {
        return jingle.attribute("action")
    }
    if let message = CallMessage(XMPPMessage(element: stanza)) {
        return switch message.action {
        case .propose: "propose"
        case .ringing: "ringing"
        case .proceed: "proceed"
        case .reject: "reject"
        case .retract: "retract"
        case .finish: "finish"
        }
    }
    guard stanza.name == "iq", let type = stanza.attribute("type"), type != "set", type != "get" else { return nil }
    return type
}
