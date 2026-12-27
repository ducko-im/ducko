import Logging
import struct os.OSAllocatedUnfairLock

private let log = Logger(label: "im.ducko.xmpp.externalservices")

/// Finds the STUN and TURN services the account's server offers for calls (XEP-0215). It asks only when told to and keeps
/// no answer, since the credentials in it expire.
public final class ExternalServicesModule: XMPPModule, Sendable {
    // MARK: - Types

    public struct Service: Sendable, Hashable {
        public enum ServiceType: String, Sendable {
            case stun
            case turn
            case turns
        }

        public enum Transport: String, Sendable {
            case udp
            case tcp
        }

        public let type: ServiceType
        /// A domain name in its ASCII form, or an IP address. An IPv6 address has no brackets.
        public let host: String
        public let port: UInt16
        public let transport: Transport
        /// Always there for a relay.
        public let credentials: Credentials?
    }

    public struct Credentials: Sendable, Hashable {
        public let username: String
        public let password: String
        /// The XEP-0082 time from which they no longer work, if the server named one.
        public let expires: String?
    }

    // MARK: - State

    private let context = OSAllocatedUnfairLock<ModuleContext?>(initialState: nil)

    public init() {}

    public func setUp(_ context: ModuleContext) {
        self.context.withLock { $0 = context }
    }

    // MARK: - Public API

    /// Asks the server for its STUN and TURN services, with fresh credentials. Empty when it offers none that can be used.
    /// A failure to ask is thrown, so that a relay that could not be found is not taken for one that does not exist.
    public func services() async throws -> [Service] {
        guard let context = context.withLock({ $0 }) else { throw XMPPClientError.notConnected }
        guard let server = JID.parse(context.domain) else { return [] }
        let info = try await ServiceDiscoveryModule.queryInfo(for: server, context: context)
        guard info.features.contains(XMPPNamespaces.externalServices) else { return [] }

        let answer = try await Self.ask(server, for: XMLElement(name: "services", namespace: XMPPNamespaces.externalServices), context: context)
        let listings = answer?.children(named: "service").compactMap(Listing.init) ?? []
        return try await withThrowingTaskGroup(of: (Int, Service?).self) { group in
            for (index, listing) in listings.enumerated() {
                group.addTask {
                    guard listing.lacksCredentials else { return (index, listing.service) }
                    return try await (index, Self.requestCredentials(for: listing, from: server, context: context))
                }
            }
            var services: [Int: Service] = [:]
            for try await (index, service) in group {
                services[index] = service
            }
            return listings.indices.compactMap { services[$0] }
        }
    }

    // MARK: - IQ Handling

    /// Acknowledges the server's news about its services. Nothing is kept that they could change.
    public func handleIQ(_ iq: XMPPIQ) -> Bool {
        guard iq.isSet, let services = iq.childElement, services.name == "services",
              services.namespace == XMPPNamespaces.externalServices,
              let context = context.withLock({ $0 }),
              isSender(iq.element.attribute("from"), exactly: BareJID(localPart: nil, domainPart: context.domain), orAbsent: true) else { return false }
        guard let result = XMPPIQ.resultReply(for: iq) else { return true }
        Task {
            do {
                try await context.sendStanza(result)
            } catch {
                log.warning("Failed to acknowledge an external services push: \(error)")
            }
        }
        return true
    }

    // MARK: - Private

    private static func ask(_ server: JID, for payload: XMLElement, context: ModuleContext) async throws -> XMLElement? {
        var iq = XMPPIQ(type: .get, to: server, id: context.generateID())
        iq.element.addChild(payload)
        return try await context.sendIQ(iq)
    }

    /// The listed service with the credentials the server gives for it, or `nil` when it gives none.
    private static func requestCredentials(for listing: Listing, from server: JID, context: ModuleContext) async throws -> Service? {
        var request = XMLElement(name: "credentials", namespace: XMPPNamespaces.externalServices)
        request.addChild(listing.identity)
        do {
            let answer = try await ask(server, for: request, context: context)
            let credentials = answer?.children(named: "service").first(where: listing.isNamed(by:)).flatMap(Credentials.init)
            return listing.service(with: credentials)
        } catch let error as XMPPStanzaError {
            log.debug("The server gives no credentials for a \(listing.type.rawValue) service: \(error.condition.rawValue)")
            return nil
        }
    }
}

/// A STUN or TURN service as the server lists it, before it is known to be usable.
private struct Listing {
    typealias Service = ExternalServicesModule.Service

    let type: Service.ServiceType
    let host: String
    let port: UInt16
    let transport: Service.Transport
    let credentials: ExternalServicesModule.Credentials?
    let isRestricted: Bool
    /// The listing as the server wrote it, which is how a later request has to name the service.
    private let attributes: [String: String]

    /// Nil for any other service, and for one whose host, port or transport makes no address.
    init?(_ element: XMLElement) {
        guard let type = element.attribute("type").flatMap(Service.ServiceType.init),
              let host = element.attribute("host").flatMap(Self.validHost) else { return nil }
        // The defaults of RFC 8489 and RFC 8656 for what a server may leave out.
        let port = element.attribute("port").map { UInt16($0) } ?? (type == .turns ? 5349 : 3478)
        let transport = element.attribute("transport").map { Service.Transport(rawValue: $0.lowercased()) } ?? (type == .turns ? .tcp : .udp)
        guard let port, port > 0, let transport else { return nil }
        self.type = type
        self.host = host
        self.port = port
        self.transport = transport
        self.credentials = ExternalServicesModule.Credentials(element)
        self.isRestricted = ["true", "1"].contains(element.attribute("restricted"))
        self.attributes = element.attributes
    }

    var lacksCredentials: Bool {
        isRestricted && credentials == nil
    }

    var service: Service? {
        service(with: credentials)
    }

    /// Nil for a relay without credentials, since TURN works with none.
    func service(with credentials: ExternalServicesModule.Credentials?) -> Service? {
        guard type == .stun || credentials != nil else { return nil }
        return Service(type: type, host: host, port: port, transport: transport, credentials: credentials)
    }

    /// What a request for credentials names the service with.
    var identity: XMLElement {
        XMLElement(name: "service", attributes: attributes.filter { ["type", "host", "port"].contains($0.key) })
    }

    /// Whether `element` is about this service. An answer to a request for credentials can also hold those of the host's
    /// other ports.
    func isNamed(by element: XMLElement) -> Bool {
        ["type", "host", "port", "transport"].allSatisfy { name in
            guard let value = element.attribute(name), let listed = attributes[name] else { return true }
            return value == listed
        }
    }

    private static func validHost(_ host: String) -> String? {
        if IDNA.isValidIPv6(host) { return host.contains("%") ? nil : host }
        return host.hasPrefix("[") ? nil : IDNA.toASCII(host)
    }
}

/// Names neither the user nor the password, so that logging a service never writes them.
extension ExternalServicesModule.Credentials: CustomStringConvertible {
    public var description: String {
        "Credentials(expires: \(expires ?? "unknown"))"
    }
}

private extension ExternalServicesModule.Credentials {
    init?(_ element: XMLElement) {
        guard let username = element.attribute("username"), !username.isEmpty,
              let password = element.attribute("password"), !password.isEmpty else { return nil }
        self.init(username: username, password: password, expires: element.attribute("expires"))
    }
}
