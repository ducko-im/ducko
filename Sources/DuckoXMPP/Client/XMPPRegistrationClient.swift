/// XEP-0077 pre-auth registration helpers. `RegistrationSession` owns the connection.
public enum XMPPRegistrationClient {
    public enum RegistrationClientError: Error {
        case connectionFailed(String)
        case tlsNegotiationFailed
        case registrationNotSupported
        case registrationFailed(String)
        case unexpectedResponse
        /// The stream or connection has ended, so a new session has to start over.
        case connectionClosed
        /// Another request on this session is still under way, so this one was not sent.
        case exchangeInProgress
    }

    /// Readable reason for a rejected registration: the server's non-blank text, else a phrase for the condition. A
    /// `conflict` reads as the username being taken (XEP-0077 §3.1).
    static func registrationFailureText(_ error: XMPPStanzaError?) -> String {
        guard let error else { return "The server gave no reason" }
        guard error.condition == .conflict else { return error.displayText }
        if let text = error.text, !text.allSatisfy(\.isWhitespace) { return text }
        return "The username is already taken"
    }

    /// Opens the stream and secures it, returning the features the server lists once TLS is active. `from` goes only in
    /// a header TLS protects (RFC 6120 §4.7.1).
    @discardableResult
    static func negotiateStream(
        connection: XMPPConnection,
        reader: EventReader,
        domain: String,
        serverName: String,
        from: String? = nil
    ) async throws -> XMLElement {
        let isDirectTLS = await connection.isDirectTLS
        try await connection.send(XMPPStreamWriter.streamOpening(to: domain, from: isDirectTLS ? from : nil))
        let features = try await awaitFeatures(reader)

        if isDirectTLS { return features }

        // STARTTLS if available
        if features.child(named: "starttls", namespace: XMPPNamespaces.tls) != nil {
            let starttls = XMLElement(name: "starttls", namespace: XMPPNamespaces.tls)
            try await connection.send(XMPPStreamWriter.stanza(starttls))

            let response = try await awaitStanza(reader)
            guard XMPPConnection.isTLSProceed(response) else {
                throw RegistrationClientError.tlsNegotiationFailed
            }

            try await connection.upgradeTLS(serverName: serverName)

            // Reopen stream after TLS
            try await connection.send(XMPPStreamWriter.streamOpening(to: domain, from: from))
            return try await awaitFeatures(reader)
        } else {
            throw RegistrationClientError.tlsNegotiationFailed
        }
    }

    /// Wraps `EventReader.awaitFeatures()` to map errors to `RegistrationClientError`.
    private static func awaitFeatures(_ reader: EventReader) async throws -> XMLElement {
        do {
            return try await reader.awaitFeatures()
        } catch is XMPPClientError {
            throw RegistrationClientError.unexpectedResponse
        }
    }

    /// Wraps `EventReader.awaitStanza()` to map errors to `RegistrationClientError`.
    private static func awaitStanza(_ reader: EventReader) async throws -> XMLElement {
        do {
            return try await reader.awaitStanza()
        } catch is XMPPClientError {
            throw RegistrationClientError.unexpectedResponse
        }
    }
}
