import DuckoTestSupport
import Testing

/// Plays the server's side of a sign-in without TLS, binding `alice@example.com/ducko`.
func simulateNoTLSConnect(_ transport: MockTransport) async {
    await transport.waitForSent(count: 1)
    await transport.simulateReceive(testServerStreamOpen)
    await transport.simulateReceive(testFeaturesNoTLS)
    await transport.waitForSent(count: 2)
    await transport.simulateReceive("<success xmlns='urn:ietf:params:xml:ns:xmpp-sasl'/>")
    await transport.waitForSent(count: 3)
    await transport.simulateReceive(testServerStreamOpen)
    await transport.simulateReceive(testFeaturesBind)
    await transport.waitForSent(count: 4)
    await transport.simulateReceive("""
    <iq type='result' id='ducko-1'><bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'><jid>alice@example.com/ducko</jid></bind></iq>
    """)
}
