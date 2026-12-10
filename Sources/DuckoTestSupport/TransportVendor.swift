import struct os.OSAllocatedUnfairLock

/// Vends the given transports one per connect, then fresh ones, so a same-account reconnect lands on a new transport
/// while the earlier one stays alive. `Sendable` because the client factory may call it off the main actor.
public final class TransportVendor: Sendable {
    private let transports: OSAllocatedUnfairLock<[MockTransport]>

    public init(_ list: [MockTransport]) {
        self.transports = OSAllocatedUnfairLock(initialState: list)
    }

    public func next() -> MockTransport {
        transports.withLock { $0.isEmpty ? MockTransport() : $0.removeFirst() }
    }
}
