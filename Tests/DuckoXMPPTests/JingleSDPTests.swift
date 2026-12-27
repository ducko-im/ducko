import DuckoTestSupport
import Testing
@testable import DuckoXMPP

/// The way of a call's description from the engine's SDP to a peer's XML and back.
enum JingleSDPTests {
    struct RoundTrip {
        /// The lines of `sdp` that a description keeps, in the form `sdp(accepted:)` writes them.
        private func keptLines(of sdp: String) -> Set<String> {
            let dropped = ["o=", "c=", "a=rtcp:", "a=rtcp-rsize", "a=rtcp-xr:", "a=msid:", "a=msid-semantic:", "a=ice-options:"]
            let lines = sdp.split(separator: "\r\n").map(String.init).filter { line in !dropped.contains { line.hasPrefix($0) } }
            return Set(lines.map { line in
                guard line.hasPrefix("m=") else { return line.replacing(" network-cost 50", with: "") }
                var words = line.split(separator: " ")
                words[1] = "9"
                return words.joined(separator: " ")
            })
        }

        @Test(arguments: [("engine-audio-offer", nil), ("engine-video-offer", nil), ("engine-restart-offer", nil),
                          ("engine-audio-answer", "engine-audio-offer"), ("engine-video-answer", "engine-video-offer"),
                          ("engine-restart-answer", "engine-restart-offer")] as [(String, String?)])
        func `the engine's descriptions survive the way through XML`(name: String, offerName: String?) throws {
            let sdp = try CallFixtures.sdp(name)
            let offer = try offerName.map { try JingleCallDescription(offer: CallFixtures.sdp($0), author: .initiator) }
            let sent = try offer.map { try JingleCallDescription(answer: sdp, to: $0) } ?? JingleCallDescription(offer: sdp, author: .initiator)

            let received = try JingleCallDescription(from: CallFixtures.received(sent.elements(under: .all)), author: sent.author)

            #expect(received == sent)
            #expect(try keptLines(of: received.sdp(accepted: nil)) == keptLines(of: sdp))
        }

        @Test(arguments: ["conversations-video-offer", "conversations-audio-accept", "dino-video-offer", "dino-audio-accept"])
        func `another app's description survives the way through SDP`(name: String) throws {
            let received = try JingleCallDescription(from: CallFixtures.jingle(name), author: .initiator)

            let written = try received.sdp(accepted: nil)

            #expect(try JingleCallDescription(offer: written, author: .initiator) == received)
        }

        @Test func `a content's categories go to the peer and come from it, without the unknown ones`() throws {
            var offer = try JingleCallDescription(offer: CallFixtures.sdp("engine-video-offer"), author: .initiator)
            var contents = offer.contents
            contents[1].categories = [.slides, .alternative]
            offer = try JingleCallDescription(author: .initiator, contents: contents, bundle: offer.bundle)

            let xml = try offer.elements(under: .all)
            let received = try JingleCallDescription(from: CallFixtures.received(xml), author: .initiator)
            let foreign = try CallFixtures.description(CallFixtures.content(description: """
            <category xmlns='urn:xmpp:jingle:apps:category:0' name='whiteboard'/><category name='slides'/>\
            <category xmlns='urn:xmpp:jingle:apps:category:0' name='sl'/>\(CallFixtures.opus)
            """))

            let written = xml.last?.child(named: "description")?.children(named: "category") ?? []
            #expect(written.map { $0.attribute("name") } == ["slides", "alt"])
            #expect(written.allSatisfy { $0.namespace == "urn:xmpp:jingle:apps:category:0" })
            #expect(received.contents.map(\.categories) == [[], [.slides, .alternative]])
            #expect(foreign.contents.map(\.categories) == [[.signLanguage]])
        }

        @Test func `a format that a peer put into a parameter without a name reaches the engine`() throws {
            let red = "<payload-type id='63' name='red' clockrate='48000' channels='2'><parameter name='' value='111/111'/></payload-type>"
            let received = try CallFixtures.description(CallFixtures.content(description: CallFixtures.opus + red))

            #expect(try received.sdp(accepted: nil).contains("a=fmtp:63 111/111\r\n"))
        }

        @Test func `feedback for all codecs, extension directions, further digests and any foundation survive`() throws {
            let sha1 = Array(repeating: "CD", count: 20).joined(separator: ":")
            let added = [
                "a=fingerprint:sha-1 \(sha1)",
                "a=rtcp-fb:* nack",
                "a=rtcp-fb:* ccm tmmbr smaxpr=120",
                "a=rtcp-fb:111 trr-int 100",
                "a=extmap:20/sendonly urn:example:sent",
                "a=extmap:21/recvonly urn:example:received with=value flag",
                "a=candidate:Hc0a80102+/ 1 udp 2122260223 192.0.2.99 50001 typ host generation 0"
            ]
            let sdp = try CallFixtures.sdp("engine-audio-offer") + added.map { $0 + "\r\n" }.joined()

            let sent = try JingleCallDescription(offer: sdp, author: .initiator)
            let elements = try sent.elements(under: .all)
            let received = try JingleCallDescription(from: CallFixtures.received(elements), author: .initiator)

            let written = try received.sdp(accepted: nil).split(separator: "\r\n").map(String.init)
            #expect(added.filter { !written.contains($0) }.isEmpty)
            let xml = elements.map(\.xmlString).joined()
            #expect(xml.contains("senders=\"initiator\" uri=\"urn:example:sent\""))
            #expect(xml.contains("senders=\"responder\" uri=\"urn:example:received\""))
        }

        @Test(arguments: [
            ("<bandwidth type='AS'>128</bandwidth>", "b=AS:128"), ("<bandwidth type='AS'>\n128\n</bandwidth>", "b=AS:128"),
            ("<bandwidth type='AS'>128&#13;&#10;a=candidate:1</bandwidth>", nil), ("<bandwidth type='A:B'>1</bandwidth>", nil),
            ("<bandwidth type='AS'>-1</bandwidth>", nil), ("<bandwidth>128</bandwidth>", nil)
        ] as [(String, String?)])
        func `a peer's bandwidth reaches the engine ahead of the attributes`(bandwidth: String, line: String?) throws {
            let received = try CallFixtures.description(CallFixtures.content(description: CallFixtures.opus + bandwidth))

            let lines = try received.sdp(accepted: nil).split(separator: "\r\n").map(String.init)

            #expect(lines.filter { $0.hasPrefix("b=") } == [line].compactMap(\.self))
            #expect(line == nil || lines.firstIndex { $0.hasPrefix("b=") } == lines.firstIndex { $0.hasPrefix("a=mid") }.map { $0 - 1 })
        }

        @Test(arguments: [
            (JingleParty.initiator, "sendonly", JingleContentSenders.initiator), (.initiator, "recvonly", .responder),
            (.responder, "sendonly", .responder), (.responder, "recvonly", .initiator),
            (.responder, "sendrecv", .both), (.initiator, "inactive", .none)
        ])
        func `a direction names who sends from its author's side`(author: JingleParty, direction: String, senders: JingleContentSenders) throws {
            let sdp = try CallFixtures.sdp("engine-audio-offer").replacing("a=sendrecv", with: "a=\(direction)")

            let description = try JingleCallDescription(offer: sdp, author: author)

            #expect(description.contents.map(\.senders) == [senders])
            #expect(try description.sdp(accepted: nil).contains("a=\(direction)\r\n"))
        }

        @Test func `a later offer keeps who added each content`() throws {
            let offer = try JingleCallDescription(offer: CallFixtures.sdp("engine-video-offer"), author: .responder, creators: ["0": .initiator])

            #expect(offer.contents.map(\.creator) == [.initiator, .responder])
        }

        @Test func `a candidate found later names its credentials to the peer's engine`() throws {
            let offer = try JingleCallDescription(offer: CallFixtures.sdp("engine-audio-offer"), author: .initiator)
            let line = "candidate:7 1 udp 2122063615 192.0.2.1 64521 typ host generation 0 ufrag cVPP network-id 1 network-cost 50"
            let candidate = try #require(JingleICECandidate(sdp: line))
            let sent = try #require(JingleTransportUpdate(for: offer.contents[0], candidates: [candidate]).element(under: .all))

            let received = try JingleTransportUpdate.updates(in: CallFixtures.received([sent]))

            #expect(received.map(\.name) == ["0"])
            #expect(received.flatMap(\.candidateLines) == ["candidate:7 1 udp 2122063615 192.0.2.1 64521 typ host generation 0 network-id 1 ufrag cVPP"])
        }
    }

    /// The rules for media without encryption.
    struct Fingerprints {
        private static let unencrypted = CallFixtures.content(name: "1", transport: "")

        @Test(arguments: [
            CallFixtures.content(transport: ""),
            CallFixtures.content(transport: "<fingerprint hash='sha-256' setup='actpass'>\(CallFixtures.fingerprintValue)</fingerprint>"),
            CallFixtures.content(transport: "<fingerprint xmlns='urn:xmpp:jingle:apps:dtls:0' hash='md5' setup='actpass'>AB:CD</fingerprint>"),
            CallFixtures.content(transport: "<fingerprint xmlns='urn:xmpp:jingle:apps:dtls:0' hash='sha-256' setup='actpass'>AB:CD</fingerprint>"),
            CallFixtures.content() + unencrypted,
            // An offered bundle is not an accepted one.
            JingleXML.bundle("0", "1") + CallFixtures.content() + unencrypted
        ])
        func `a content without a usable fingerprint gets no description`(contents: String) throws {
            let description = try CallFixtures.description(contents)

            #expect(throws: JingleCallError.missingFingerprint) { try description.sdp(accepted: nil) }
            #expect(throws: JingleCallError.missingFingerprint) { try description.requireFingerprints(accepted: nil) }
            #expect(throws: JingleCallError.missingFingerprint) { try description.elements(under: .all) }
        }

        @Test func `a content in an accepted bundle repeats the bundle's fingerprint and credentials`() throws {
            let offer = try CallFixtures.description(JingleXML.bundle("0", "1") + CallFixtures.content() + CallFixtures.content(name: "1"))
            let answer = try CallFixtures.description(
                JingleXML.bundle("0", "1") + CallFixtures.content() + CallFixtures.content(name: "1", credentials: "", transport: ""), author: .responder
            )

            let sdp = try answer.sdp(accepted: JingleAcceptedBundle(offered: offer.bundle, answered: answer.bundle))

            let second = try #require(sdp.split(separator: "m=audio").last)
            for line in ["a=mid:1", "a=ice-ufrag:abcd", "a=ice-pwd:0123456789abcdefghijkl", "a=fingerprint:sha-256 \(CallFixtures.fingerprintValue)"] {
                #expect(second.contains(line + "\r\n"))
            }
        }

        /// Each answer leaves content `1` without a fingerprint and without a bundle both sides agreed on.
        @Test(arguments: [
            (offered: JingleXML.bundle("0", "1"), answered: JingleXML.bundle("0")),
            (offered: JingleXML.bundle("0", "1"), answered: ""),
            (offered: JingleXML.bundle("0"), answered: JingleXML.bundle("0", "1")),
            (offered: "", answered: JingleXML.bundle("0", "1")),
            // The bundle's first content carries the fingerprint, and this one has none either.
            (offered: JingleXML.bundle("0", "1"), answered: JingleXML.bundle("1", "0"))
        ])
        func `a bundle that was not accepted does not stand in for a fingerprint`(offered: String, answered: String) throws {
            let offer = try CallFixtures.description(offered + CallFixtures.content() + CallFixtures.content(name: "1"))
            let answer = try CallFixtures.description(answered + CallFixtures.content() + Self.unencrypted, author: .responder)
            let accepted = JingleAcceptedBundle(offered: offer.bundle, answered: answer.bundle)

            #expect(throws: JingleCallError.missingFingerprint) { try answer.sdp(accepted: accepted) }
        }

        @Test func `the engine's own description without a fingerprint is refused`() throws {
            let sdp = try CallFixtures.sdp("engine-audio-offer").replacing("a=fingerprint:", with: "a=no-fingerprint:")

            #expect(throws: JingleCallError.missingFingerprint) { try JingleCallDescription(offer: sdp, author: .initiator) }
        }
    }

    /// What an answer may take from an offer (XEP-0293, XEP-0294).
    struct Answers {
        /// The description an answer gives to an offer whose audio carries `offered` lines when the engine answers with
        /// `answered`.
        private func answer(offered: [String], answered: [String]) throws -> XMLElement {
            let offer = try JingleCallDescription(offer: sdp(offered), author: .initiator)
            let answer = try JingleCallDescription(answer: sdp(answered), to: offer)
            let content = try #require(CallFixtures.received(answer.elements(under: .all)).child(named: "content"))
            return try #require(content.child(named: "description"))
        }

        private func sdp(_ lines: [String]) throws -> String {
            try CallFixtures.sdp("engine-audio-offer").split(separator: "\r\n")
                .filter { !$0.hasPrefix("a=rtcp-fb") && !$0.hasPrefix("a=extmap") }
                .joined(separator: "\r\n") + "\r\n" + lines.map { $0 + "\r\n" }.joined()
        }

        /// The feedback in `description` as SDP would put it, with `*` for what applies to every codec.
        private func feedback(in description: XMLElement) -> Set<String> {
            func lines(in element: XMLElement, for number: String) -> [String] {
                element.children(named: "rtcp-fb").map { fb in
                    ([number, fb.attribute("type"), fb.attribute("subtype")] as [String?]).compactMap(\.self).joined(separator: " ")
                } + element.children(named: "rtcp-fb-trr-int").map { "\(number) trr-int \($0.attribute("value") ?? "")" }
            }
            return Set(lines(in: description, for: "*") + description.children(named: "payload-type").flatMap { lines(in: $0, for: $0.attribute("id") ?? "") })
        }

        struct FeedbackCase: CustomTestStringConvertible {
            let testDescription: String
            let offered: [String]
            let answered: [String]
            let sent: Set<String>
        }

        @Test(arguments: [
            FeedbackCase(testDescription: "unsupported kinds go", offered: ["111 nack", "111 ack rpsi"], answered: ["111 nack"], sent: ["111 nack"]),
            FeedbackCase(testDescription: "nothing is added", offered: ["111 nack"], answered: ["111 nack", "111 transport-cc", "9 nack"], sent: ["111 nack"]),
            FeedbackCase(testDescription: "an offer for all codecs stays one", offered: ["* nack"], answered: ["111 nack"], sent: ["* nack"]),
            FeedbackCase(testDescription: "an interval is not altered", offered: ["111 nack", "111 trr-int 100"], answered: ["111 nack", "111 trr-int 50"], sent: ["111 nack"]),
            FeedbackCase(testDescription: "no kind left", offered: ["111 ack rpsi"], answered: [], sent: ["* trr-int 0"]),
            FeedbackCase(testDescription: "no kind left, interval offered", offered: ["* ack rpsi", "* trr-int 100"], answered: [], sent: ["* trr-int 100"]),
            FeedbackCase(testDescription: "none offered", offered: [], answered: ["111 nack"], sent: [])
        ])
        func `feedback is kept unchanged or removed`(example: FeedbackCase) throws {
            let description = try answer(offered: example.offered.map { "a=rtcp-fb:\($0)" }, answered: example.answered.map { "a=rtcp-fb:\($0)" })

            #expect(feedback(in: description) == example.sent)
        }

        struct ExtensionCase: CustomTestStringConvertible {
            let offered: String
            let answered: String
            /// `nil` when the answer leaves the extension out.
            let senders: String?

            var testDescription: String {
                "\(offered) answered by \(answered)"
            }
        }

        /// The answer's directions are the responder's own.
        @Test(arguments: [
            ExtensionCase(offered: "1 urn:x", answered: "1 urn:x", senders: "both"),
            ExtensionCase(offered: "1 urn:x", answered: "1/sendonly urn:x", senders: "responder"),
            ExtensionCase(offered: "1/sendonly urn:x", answered: "1/recvonly urn:x", senders: "initiator"),
            ExtensionCase(offered: "1/sendonly urn:x", answered: "1 urn:x", senders: "initiator"),
            ExtensionCase(offered: "1/sendonly urn:x", answered: "1/sendonly urn:x", senders: nil),
            ExtensionCase(offered: "1 urn:x", answered: "1 urn:y", senders: nil),
            ExtensionCase(offered: "1 urn:x", answered: "2 urn:x", senders: nil),
            ExtensionCase(offered: "4096 urn:x", answered: "2 urn:x", senders: "both")
        ])
        func `an extension is only narrowed or removed`(example: ExtensionCase) throws {
            let description = try answer(offered: ["a=extmap:\(example.offered)"], answered: ["a=extmap:\(example.answered)"])

            let sent = description.children(named: "rtp-hdrext")
            #expect(sent.map { $0.attribute("senders") ?? "both" } == [example.senders].compactMap(\.self))
        }

        @Test func `an answer with a content or a bundle the offer lacks is refused`() throws {
            let offer = try JingleCallDescription(offer: CallFixtures.sdp("engine-audio-offer"), author: .initiator)
            let unbundled = try JingleCallDescription(offer: CallFixtures.sdp("engine-audio-offer").replacing("a=group:BUNDLE 0\r\n", with: ""), author: .initiator)

            #expect(throws: JingleCallError.mismatchedAnswer) { try JingleCallDescription(answer: CallFixtures.sdp("engine-video-answer"), to: offer) }
            #expect(throws: JingleCallError.mismatchedAnswer) { try JingleCallDescription(answer: CallFixtures.sdp("engine-audio-answer"), to: unbundled) }
        }

        @Test func `a content the engine rejects is named`() throws {
            let offer = try JingleCallDescription(offer: CallFixtures.sdp("engine-video-offer"), author: .initiator)
            let answer = try CallFixtures.sdp("engine-video-answer").replacing("m=video 9 ", with: "m=video 0 ")

            #expect(throws: JingleCallError.rejectedContent(name: "1")) { try JingleCallDescription(answer: answer, to: offer) }
        }
    }

    /// A description comes from a stranger.
    struct HostileInput {
        /// Attributes that end up in an SDP line, each with a value that would start a line of its own.
        @Test(arguments: [
            CallFixtures.content(name: "0EVIL"),
            CallFixtures.content(description: "<payload-type id='111' name='opusEVIL' clockrate='48000'/>"),
            CallFixtures.content(description: CallFixtures.opus + "<payload-type id='112' name='x' clockrate='8000'><parameter name='aEVIL' value='b'/><parameter name='a' value='bEVIL'/></payload-type>"),
            CallFixtures.content(description: CallFixtures.opus + "<rtcp-fb xmlns='urn:xmpp:jingle:apps:rtp:rtcp-fb:0' type='nackEVIL'/>"),
            CallFixtures.content(description: CallFixtures.opus + "<rtcp-fb xmlns='urn:xmpp:jingle:apps:rtp:rtcp-fb:0' type='nack' subtype='pliEVIL'/>"),
            CallFixtures.content(description: CallFixtures.opus + "<rtp-hdrext xmlns='urn:xmpp:jingle:apps:rtp:rtp-hdrext:0' id='1' uri='urn:xEVIL'/>"),
            CallFixtures.content(description: CallFixtures.opus + "<source xmlns='urn:xmpp:jingle:apps:rtp:ssma:0' ssrc='1'><parameter name='cname' value='xEVIL'/></source>"),
            CallFixtures.content(description: CallFixtures.opus + "<ssrc-group xmlns='urn:xmpp:jingle:apps:rtp:ssma:0' semantics='FIDEVIL'><source ssrc='1'/></ssrc-group>"),
            CallFixtures.content(credentials: "ufrag='abcdEVIL' pwd='0123456789abcdefghijkl'"),
            CallFixtures.content(credentials: "ufrag='abcd' pwd='0123456789abcdefghijklEVIL'"),
            CallFixtures.content(transport: CallFixtures.fingerprint.replacing("</fingerprint>", with: "EVIL</fingerprint>")),
            CallFixtures.content(transport: CallFixtures.fingerprint + JingleXML.hostCandidate(foundation: "1EVIL")),
            CallFixtures.content(transport: CallFixtures.fingerprint + JingleXML.hostCandidate(ip: "192.0.2.1EVIL")),
            JingleXML.bundle("0", "1EVIL") + CallFixtures.content()
        ], ["&#xA;", "&#xD;&#xA;", "&#xD;"])
        func `a line break in an attribute adds no line to the SDP`(contents: String, lineBreak: String) {
            let xml = contents.replacing("EVIL", with: lineBreak + "a=evil")

            let sdp = try? CallFixtures.description(xml).sdp(accepted: nil)

            #expect(sdp?.contains("evil") != true)
        }

        @Test(arguments: [
            "",
            CallFixtures.content() + CallFixtures.content(),
            CallFixtures.content().replacing("creator='initiator'", with: "creator='nobody'"),
            CallFixtures.content().replacing("creator='initiator'", with: "creator='initiator' senders='all'"),
            CallFixtures.content().replacing("name='0'", with: "name='two words'"),
            CallFixtures.content(description: ""),
            CallFixtures.content(description: CallFixtures.opus + CallFixtures.opus),
            CallFixtures.content(description: "<payload-type id='256' name='x' clockrate='1'/><payload-type id='-1'/><payload-type id='99999999999999999999'/>"),
            CallFixtures.content(description: CallFixtures.opus + "<rtcp-mux/><rtcp-mux/>"),
            CallFixtures.content(credentials: "ufrag='abcd'"),
            CallFixtures.content(credentials: "ufrag='abc' pwd='0123456789abcdefghijkl'"),
            CallFixtures.content(transport: CallFixtures.fingerprint.replacing("actpass", with: "holdconn")),
            CallFixtures.content(transport: CallFixtures.fingerprint + CallFixtures.fingerprint.replacing("actpass", with: "active")),
            JingleXML.bundle("0") + JingleXML.bundle("0") + CallFixtures.content(),
            JingleXML.bundle("0", "0") + CallFixtures.content(),
            JingleXML.bundle() + CallFixtures.content(),
            (0 ... 16).map { CallFixtures.content(name: "\($0)") }.joined(),
            CallFixtures.content(transport: CallFixtures.fingerprint + String(repeating: "<candidate/>", count: 129)),
            CallFixtures.content(description: CallFixtures.opus + String(repeating: "<source xmlns='urn:xmpp:jingle:apps:rtp:ssma:0' ssrc='1'/>", count: 65)),
            CallFixtures.content(description: CallFixtures.opus + String(repeating: "<source xmlns='urn:xmpp:jingle:apps:rtp:ssma:0' ssrc='1'/>", count: 2))
        ])
        func `a contradictory or oversized description is refused`(contents: String) {
            #expect(throws: JingleCallError.malformed) { try CallFixtures.description(contents) }
        }

        @Test func `a content over another transport or without audio and video says so`() {
            let raw = CallFixtures.content().replacing("transports:ice-udp:1", with: "transports:raw-udp:1")
            let file = CallFixtures.content().replacing("apps:rtp:1", with: "apps:file-transfer:5")

            #expect(throws: JingleCallError.unsupportedTransport) { try CallFixtures.description(raw) }
            #expect(throws: JingleCallError.unsupportedApplication) { try CallFixtures.description(file) }
            #expect(throws: JingleCallError.unsupportedApplication) { try CallFixtures.description(CallFixtures.content(media: "text")) }
        }

        /// Looking up a host name would show the user's name server to whoever chose the name.
        @Test(arguments: [
            "ip='host.example'", "ip='4f2c1a90.local'", "ip='fe80::1%en0'", "ip='192.0.2.1&#x20;x'", "ip='192.0.2.256'", "ip=''",
            "port='65536'", "port='-1'", "priority='4294967296'", "component='0'", "component='257'", "protocol='tcp'", "type='other'"
        ])
        func `a candidate this side cannot use is left out`(attribute: String) throws {
            let good = JingleXML.hostCandidate()
            let name = try #require(attribute.split(separator: "=").first)
            let bad = try good.replacing(Regex("\(name)='[^']*'"), with: attribute)

            let description = try CallFixtures.description(CallFixtures.content(transport: CallFixtures.fingerprint + bad + good))

            #expect(bad != good)
            #expect(description.contents.map(\.transport.candidates.count) == [1])
        }

        @Test func `a bundle that names an unknown content reaches no engine`() throws {
            let description = try CallFixtures.description(JingleXML.bundle("0", "9") + CallFixtures.content())

            #expect(throws: JingleCallError.malformed) { try description.sdp(accepted: nil) }
        }

        @Test(arguments: ["", "m=", "m=audio", "m=audio 9\r\na=mid:0", "a=group:BUNDLE\r\nm=audio 9 UDP/TLS/RTP/SAVPF 0\r\na=mid:", String(repeating: "m=audio 9 x 0\r\n", count: 100)])
        func `broken SDP is refused`(sdp: String) {
            #expect(throws: JingleCallError.malformed) { try JingleCallDescription(offer: sdp, author: .initiator) }
        }
    }
}
