import DuckoCore
import Foundation

/// What the Accounts detail shows for an account's connection, blocked contacts, server contact and bottom buttons.
enum AccountDetailDisplay {
    struct Connection: Equatable {
        let text: String
        /// Whether the lock and Details… show, because the connection is encrypted.
        let showsEncryptionDetails: Bool
    }

    struct BlockedContacts: Equatable {
        let text: String
        let isManageEnabled: Bool
    }

    /// The outcome of looking up the server's contact addresses.
    enum ServerContactLookup {
        case loaded(ServerInfo)
        case failed
    }

    struct ServerContact: Equatable {
        let text: String
        /// Where the text links to, when it shows an address that may open.
        let url: URL?
        /// Whether Details… shows, because the server lists more than the address shown.
        let showsDetails: Bool
    }

    struct BottomButtons: Equatable {
        enum Trailing: Equatable {
            case changePassword(isEnabled: Bool)
            case signInWithBrowser
        }

        let isUnregisterEnabled: Bool
        let trailing: Trailing
    }

    static func connection(_ state: AccountService.ConnectionState?, tlsInfo: TLSInfo?) -> Connection {
        switch state {
        case .connected:
            if let tlsInfo {
                Connection(text: "Encrypted · \(tlsInfo.protocolVersion)", showsEncryptionDetails: true)
            } else {
                Connection(text: "Not encrypted", showsEncryptionDetails: false)
            }
        case .connecting:
            Connection(text: "Connecting…", showsEncryptionDetails: false)
        case .disconnected, .error, .none:
            Connection(text: "Not connected", showsEncryptionDetails: false)
        }
    }

    /// The block list is only known while connected, so the count shows only then.
    static func blockedContacts(_ state: AccountService.ConnectionState?, count: Int) -> BlockedContacts {
        isConnected(state)
            ? BlockedContacts(text: "\(count)", isManageEnabled: true)
            : BlockedContacts(text: "Not connected", isManageEnabled: false)
    }

    /// The first address in `ContactAddressType` order, with Details… when the server lists more.
    static func serverContact(_ lookup: ServerContactLookup) -> ServerContact {
        switch lookup {
        case let .loaded(info):
            let ordered = ContactAddressType.allCases.flatMap { type in info.contactAddresses.filter { $0.type == type } }
            guard let first = ordered.first else {
                return ServerContact(text: "None listed", url: nil, showsDetails: false)
            }
            return ServerContact(text: displayText(of: first.address), url: link(for: first.address), showsDetails: ordered.count > 1)
        case .failed:
            return ServerContact(text: "Unavailable", url: nil, showsDetails: false)
        }
    }

    /// Where a server's contact address links to: only an address that a link in a message may open too, and any other
    /// address stays plain text.
    static func link(for address: String) -> URL? {
        var text = address
        if XMPPLink(address) != nil {
            // `URL(string:)` encodes an escape such as `%0A` again when it finds anything else to encode.
            text = address.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed.union(CharacterSet(charactersIn: "%#"))) ?? address
        }
        guard let url = URL(string: text), MessageLinks.opens(url) else { return nil }
        return url
    }

    /// Unregister and Change Password need a connection; Sign In with Browser… makes one.
    static func bottomButtons(_ state: AccountService.ConnectionState?, signInMethod: SignInMethod) -> BottomButtons {
        let connected = isConnected(state)
        return switch signInMethod {
        case .password:
            BottomButtons(isUnregisterEnabled: connected, trailing: .changePassword(isEnabled: connected))
        case .browser:
            BottomButtons(isUnregisterEnabled: connected, trailing: .signInWithBrowser)
        }
    }

    static func isConnected(_ state: AccountService.ConnectionState?) -> Bool {
        if case .connected = state { return true }
        return false
    }

    /// A mail or XMPP address without its scheme, and any other address as it is.
    private static func displayText(of address: String) -> String {
        guard let scheme = URL(string: address)?.scheme?.lowercased(), scheme == "mailto" || scheme == "xmpp" else { return address }
        return String(address.dropFirst(scheme.count + 1))
    }
}
