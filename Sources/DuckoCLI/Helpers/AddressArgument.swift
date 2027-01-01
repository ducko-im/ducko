import DuckoCore
import DuckoXMPP

/// An address argument: an address as typed, or an `xmpp:` link in its place.
struct AddressArgument {
    let jid: JID
    /// What the link asks for, or nil for a typed address.
    private let action: XMPPLink.Action?

    /// Refuses a typed address with a resource unless `acceptsResource`. A link's resource is dropped. The error names
    /// a link without its query, which can hold a password.
    init(_ argument: String, acceptsResource: Bool = false) throws {
        if XMPPLink.hasScheme(argument) {
            guard let link = XMPPLink(argument) else {
                throw CLIError.invalidJID(String(argument.unicodeScalars.prefix { $0 != "?" }))
            }
            self.jid = .bare(link.jid)
            self.action = link.action
        } else {
            guard let jid = acceptsResource ? JID.parse(argument) : BareJID.parse(argument).map(JID.bare) else {
                throw CLIError.invalidJID(argument)
            }
            self.jid = jid
            self.action = nil
        }
    }

    var bareJID: BareJID {
        jid.bareJID
    }

    /// The password a link to join a room carries.
    var password: RedactedText? {
        if case let .join(password) = action { password } else { nil }
    }

    /// The name a link to add a contact carries.
    var name: String? {
        if case let .addContact(name, _) = action { name } else { nil }
    }

    /// The group a link to add a contact carries.
    var group: String? {
        if case let .addContact(_, group) = action { group } else { nil }
    }
}
