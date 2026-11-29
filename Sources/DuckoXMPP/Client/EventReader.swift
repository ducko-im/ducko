/// Reads a connection's events on the caller's isolation.
///
/// One isolation domain owns the reader at a time, and the compiler checks every handoff between domains (`sending`).
/// It cannot stop two reentrant calls on an actor that stores the reader from reading at once, so such an owner rejects
/// overlapping reads itself.
final class EventReader {
    private var iterator: AsyncStream<XMLStreamEvent>.Iterator
    /// The `xml:lang` of the last stream header read, which the stanzas on that stream inherit (RFC 6120 §4.7.4).
    private(set) var streamLang: String?

    init(_ stream: AsyncStream<XMLStreamEvent>) {
        self.iterator = stream.makeAsyncIterator()
    }

    nonisolated(nonsending) func next() async -> XMLStreamEvent? {
        await iterator.next(isolation: #isolation)
    }

    nonisolated(nonsending) func awaitNextEvent() async throws -> XMLStreamEvent {
        guard let event = await iterator.next(isolation: #isolation) else {
            throw XMPPClientError.unexpectedStreamState("Stream ended unexpectedly")
        }
        return event
    }

    nonisolated(nonsending) func awaitFeatures() async throws -> XMLElement {
        let openEvent = try await awaitNextEvent()
        guard case let .streamOpened(attributes) = openEvent else {
            throw XMPPClientError.unexpectedStreamState("Expected stream opened")
        }
        // RFC 6120 §4.7.5: reject unsupported stream versions.
        if let version = attributes["version"], version != "1.0" {
            throw XMPPClientError.unexpectedStreamState("Unsupported stream version: \(version)")
        }
        streamLang = attributes["xml:lang"]
        return try await awaitFeaturesElement()
    }

    /// Awaits a `<features>` element on the current stream, without a preceding stream header.
    nonisolated(nonsending) func awaitFeaturesElement() async throws -> XMLElement {
        let featuresEvent = try await awaitNextEvent()
        guard case let .stanzaReceived(features) = featuresEvent, features.name == "features" else {
            throw XMPPClientError.unexpectedStreamState("Expected stream features")
        }
        return features
    }

    nonisolated(nonsending) func awaitStanza() async throws -> XMLElement {
        let event = try await awaitNextEvent()
        guard case let .stanzaReceived(element) = event else {
            throw XMPPClientError.unexpectedStreamState("Expected stanza")
        }
        return element
    }
}
