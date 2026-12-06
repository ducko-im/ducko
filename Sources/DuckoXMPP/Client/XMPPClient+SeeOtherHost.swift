extension XMPPClient {
    /// Extracts host and optional port from a `<see-other-host>` stream error element.
    static func parseSeeOtherHost(from element: XMLElement) -> (String, UInt16?)? {
        guard let value = element.child(named: "see-other-host", namespace: XMPPNamespaces.streams)?.textContent else { return nil }
        return parseServerEndpoint(value)
    }
}
