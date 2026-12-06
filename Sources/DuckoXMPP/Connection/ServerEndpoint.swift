/// Splits an endpoint a server names, "domainpart:port" with an IPv6 address in brackets (RFC 6120 §4.9.3.19), into its
/// host and optional port. Nil when its brackets, host or port cannot be read. An IPv6 address without brackets, which
/// holds more than one colon, is taken whole as the host.
func parseServerEndpoint(_ value: String) -> (host: String, port: UInt16?)? {
    let host: Substring
    let port: Substring?
    if value.hasPrefix("[") {
        guard let close = value.firstIndex(of: "]") else { return nil }
        host = value[value.index(after: value.startIndex) ..< close]
        let rest = value[value.index(after: close)...]
        guard rest.isEmpty || rest.hasPrefix(":") else { return nil }
        port = rest.isEmpty ? nil : rest.dropFirst()
    } else if let colon = value.lastIndex(of: ":"), value.firstIndex(of: ":") == colon {
        host = value[..<colon]
        port = value[value.index(after: colon)...]
    } else {
        host = value[...]
        port = nil
    }
    guard !host.isEmpty else { return nil }
    guard let port else { return (String(host), nil) }
    guard let number = UInt16(port), number > 0 else { return nil }
    return (String(host), number)
}
