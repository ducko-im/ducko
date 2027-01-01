import DuckoXMPP
import Foundation

/// An `xmpp:` link to a person or room (RFC 5122), with what it asks for (XEP-0147). Links come from strangers, so one
/// only fills in what the user then confirms.
public struct XMPPLink: Sendable, Hashable {
    public enum Action: Sendable, Hashable {
        case none
        case message(body: RedactedText?)
        /// The name and group are on one line.
        case addContact(name: String?, group: String?)
        case join(password: RedactedText?)
    }

    /// The normalized address of the person or room, which always has a local part.
    public let jid: BareJID
    public let action: Action

    public var address: String {
        jid.description
    }

    private static let scheme = "xmpp:"
    /// The most scalars taken of a message's text or of a contact's name or group. The message field lays a paragraph out
    /// whole on the main thread, however few of its lines it shows.
    private static let maxTextLength = 10000
    /// The most octets of an action's or a key's name, longer than any known one. Comparing a text takes time that grows
    /// with the square of a run of combining marks in it.
    private static let maxNameLength = 16

    /// `text` read as exactly one link. Nil for anything else, and for a link without a local part and a domain.
    public init?(_ text: String) {
        guard Self.hasScheme(text) else { return nil }
        let link = text.unicodeScalars.dropFirst(Self.scheme.count).prefix { $0 != "#" }
        let (path, query) = Self.halves(of: link, at: "?")
        guard let jid = Self.jid(in: path) else { return nil }
        self.jid = jid
        self.action = query.map(Self.action(in:)) ?? .none
    }

    public init?(url: URL) {
        self.init(url.absoluteString)
    }

    /// Whether `text` starts as a link does. It can still lack a usable address.
    public static func hasScheme(_ text: String) -> Bool {
        // By scalars, because a combining mark after a separator forms one `Character` with it.
        String(text.unicodeScalars.prefix(scheme.count)).lowercased() == scheme
    }

    // MARK: - Address

    private static func jid(in path: Substring.UnicodeScalarView) -> BareJID? {
        var path = path
        if path.starts(with: "//".unicodeScalars) {
            // The authority names the account to use, which RFC 5122 lets a client with accounts of its own ignore.
            guard let afterAuthority = halves(of: path.dropFirst(2), at: "/").after else { return nil }
            path = afterAuthority
        }
        let parts = halves(of: halves(of: path, at: "/").before, at: "@")
        guard let localPart = decodedAddressPart(parts.before),
              let domainPart = parts.after.flatMap(decodedAddressPart),
              let jid = BareJID(localPart: localPart, domainPart: domainPart),
              // A slash in an IPv6 zone passes as part of the domain, but reads back as a resource.
              BareJID.parse(jid.description) == jid
        else { return nil }
        return jid
    }

    /// `part` percent-decoded, or nil when it then holds whitespace or a control character. `BareJID` alone would take
    /// a NUL after an IPv4 address.
    private static func decodedAddressPart(_ part: Substring.UnicodeScalarView) -> String? {
        guard let text = decoded(part),
              !text.unicodeScalars.contains(where: { $0.properties.isWhitespace || $0.properties.generalCategory == .control })
        else { return nil }
        return text
    }

    // MARK: - Action

    /// The keys an action can take. Any other is ignored.
    private enum Key: String {
        case body, name, group, password
    }

    private static func action(in query: Substring.UnicodeScalarView) -> Action {
        let (name, parameters) = halves(of: query, at: ";")
        let values = parameters.map(values(in:)) ?? [:]
        switch decodedName(name)?.lowercased() {
        case "message":
            return .message(body: values[.body].map(RedactedText.init))
        case "roster", "subscribe":
            return .addContact(name: values[.name], group: values[.group])
        case "join":
            return .join(password: values[.password].map(RedactedText.init))
        default:
            return .none
        }
    }

    /// The first usable value of each key. One that can't be decoded is not usable.
    private static func values(in parameters: Substring.UnicodeScalarView) -> [Key: String] {
        var values: [Key: String] = [:]
        for parameter in parameters.split(separator: ";") {
            let pair = halves(of: parameter, at: "=")
            guard let key = decodedName(pair.before).flatMap(Key.init), values[key] == nil,
                  let value = pair.after.flatMap(decoded) else { continue }
            values[key] = usable(value, for: key)
        }
        return values
    }

    /// What `key` takes of `value`, a password exactly as it is. Nil when nothing is left.
    private static func usable(_ value: String, for key: Key) -> String? {
        let usable: String? = switch key {
        case .body: text(of: value)
        case .name, .group: text(of: value).collapsedToOneLine
        case .password: value
        }
        return usable?.isEmpty == false ? usable : nil
    }

    private static func decodedName(_ name: Substring.UnicodeScalarView) -> String? {
        decoded(name).flatMap { $0.utf8.count <= maxNameLength ? $0 : nil }
    }

    // MARK: - Text

    /// The characters of `value` that fit in `maxTextLength`, with every line break as a line feed and no other control
    /// character than a tab. Percent-encoding can carry ones that no message from a server can, such as the escape that
    /// starts a terminal sequence.
    private static func text(of value: String) -> String {
        var text = String.UnicodeScalarView()
        var length = 0
        for character in value {
            let scalars = character.isNewline ? ["\n"] : character.unicodeScalars.filter { $0.properties.generalCategory != .control || $0 == "\t" }
            length += scalars.count
            guard length <= maxTextLength else { break }
            text.append(contentsOf: scalars)
        }
        return String(text)
    }

    /// What comes before and after the first `separator`. Without one, everything comes before it.
    private static func halves(
        of text: Substring.UnicodeScalarView, at separator: Unicode.Scalar
    ) -> (before: Substring.UnicodeScalarView, after: Substring.UnicodeScalarView?) {
        guard let index = text.firstIndex(of: separator) else { return (text, nil) }
        return (text[..<index], text[text.index(after: index)...])
    }

    private static func decoded(_ text: Substring.UnicodeScalarView) -> String? {
        String(text).removingPercentEncoding
    }
}
