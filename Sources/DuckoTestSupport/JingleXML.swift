/// The parts of a call's `<jingle/>` that tests of more than one module write out.
public enum JingleXML {
    /// The line of an address on the device's own network, as the media engine announces it.
    public static let hostCandidateLine = "candidate:1 1 udp 2122260223 192.0.2.99 50001 typ host generation 0"

    /// The group that sends the contents `names` over one connection.
    public static func bundle(_ names: String...) -> String {
        bundle(names)
    }

    public static func bundle(_ names: [String]) -> String {
        "<group xmlns='urn:xmpp:jingle:apps:grouping:0' semantics='BUNDLE'>\(names.map { "<content name='\($0)'/>" }.joined())</group>"
    }

    /// An address on the peer's own network.
    public static func hostCandidate(foundation: String = "1", ip: String = "192.0.2.1") -> String {
        "<candidate component='1' foundation='\(foundation)' ip='\(ip)' port='9' priority='1' protocol='udp' type='host'/>"
    }
}
