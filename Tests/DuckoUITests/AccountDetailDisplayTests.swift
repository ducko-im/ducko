import DuckoCore
import DuckoXMPP
import Foundation
import Testing
@testable import DuckoUI

private let connected = AccountService.ConnectionState.connected(FullJID.parse("alice@example.com/ducko")!)

private let notConnectedStates: [AccountService.ConnectionState?] = [nil, .disconnected, .connecting, .error("Refused")]

struct AccountDetailDisplayTests {
    // MARK: - Connection

    @Test func `a connection over TLS reads encrypted with its version and offers Details`() {
        let connection = AccountDetailDisplay.connection(connected, tlsInfo: TLSInfo(protocolVersion: "TLS 1.3", cipherSuite: nil))

        #expect(connection == .init(text: "Encrypted · TLS 1.3", showsEncryptionDetails: true))
    }

    @Test func `a connection without TLS reads not encrypted`() {
        #expect(AccountDetailDisplay.connection(connected, tlsInfo: nil) == .init(text: "Not encrypted", showsEncryptionDetails: false))
    }

    @Test(arguments: [
        (AccountService.ConnectionState?.some(.connecting), "Connecting…"),
        (nil, "Not connected"),
        (.disconnected, "Not connected"),
        (.error("Refused"), "Not connected")
    ])
    func `a connection not yet up reads its state, without Details`(state: AccountService.ConnectionState?, text: String) {
        let connection = AccountDetailDisplay.connection(state, tlsInfo: TLSInfo(protocolVersion: "TLS 1.3", cipherSuite: nil))

        #expect(connection == .init(text: text, showsEncryptionDetails: false))
    }

    // MARK: - Blocked contacts

    @Test func `blocked contacts show their count while connected`() {
        #expect(AccountDetailDisplay.blockedContacts(connected, count: 2) == .init(text: "2", isManageEnabled: true))
    }

    @Test(arguments: notConnectedStates)
    func `blocked contacts can't be managed while not connected`(state: AccountService.ConnectionState?) {
        #expect(AccountDetailDisplay.blockedContacts(state, count: 2) == .init(text: "Not connected", isManageEnabled: false))
    }

    // MARK: - Server contact

    @Test func `the server contact shows the first address by type, with Details only when there are more`() {
        let several = ServerInfo(contactAddresses: [
            ContactAddress(type: .support, address: "xmpp:help@example.com"),
            ContactAddress(type: .admin, address: "mailto:admin@example.com")
        ])
        let one = ServerInfo(contactAddresses: [ContactAddress(type: .abuse, address: "https://example.com/abuse")])

        let first = AccountDetailDisplay.serverContact(.loaded(several))
        let only = AccountDetailDisplay.serverContact(.loaded(one))

        #expect(first == .init(text: "admin@example.com", url: URL(string: "mailto:admin@example.com"), showsDetails: true))
        #expect(only == .init(text: "https://example.com/abuse", url: URL(string: "https://example.com/abuse"), showsDetails: false))
    }

    @Test(arguments: ["https://example.com/abuse", "http://example.com/abuse", "mailto:admin@example.com"])
    func `a web or mail contact address links`(address: String) {
        let contact = AccountDetailDisplay.serverContact(.loaded(ServerInfo(contactAddresses: [ContactAddress(type: .admin, address: address)])))

        #expect(contact.url == URL(string: address))
    }

    @Test(arguments: [
        ("xmpp:help@example.com", "xmpp:help@example.com"),
        ("xmpp:help@example.com?message;body=caf\u{E9}%0Aa%3Bb", "xmpp:help@example.com?message;body=caf%C3%A9%0Aa%3Bb")
    ])
    func `an address of a person or room links, with what it carries intact`(address: String, url: String) {
        #expect(AccountDetailDisplay.link(for: address)?.absoluteString == url)
    }

    @Test func `an address of a person or room shows without its scheme`() {
        let contact = AccountDetailDisplay.serverContact(.loaded(ServerInfo(contactAddresses: [ContactAddress(type: .admin, address: "xmpp:help@example.com")])))

        #expect(contact == .init(text: "help@example.com", url: URL(string: "xmpp:help@example.com"), showsDetails: false))
    }

    @Test(arguments: [
        ("xmpp:example.com", "example.com"),
        ("file:///etc/passwd", "file:///etc/passwd"),
        ("x-custom-app:open", "x-custom-app:open")
    ])
    func `any other contact address shows as text without a link`(address: String, text: String) {
        let contact = AccountDetailDisplay.serverContact(.loaded(ServerInfo(contactAddresses: [ContactAddress(type: .admin, address: address)])))

        #expect(contact == .init(text: text, url: nil, showsDetails: false))
        #expect(AccountDetailDisplay.link(for: address) == nil)
    }

    @Test func `a server with no contact reads None listed, and a failed lookup Unavailable`() {
        #expect(AccountDetailDisplay.serverContact(.loaded(ServerInfo(contactAddresses: []))) == .init(text: "None listed", url: nil, showsDetails: false))
        #expect(AccountDetailDisplay.serverContact(.failed) == .init(text: "Unavailable", url: nil, showsDetails: false))
    }

    // MARK: - Bottom buttons

    @Test func `a connected password account can unregister and change its password`() {
        let buttons = AccountDetailDisplay.bottomButtons(connected, signInMethod: .password)

        #expect(buttons == .init(isUnregisterEnabled: true, trailing: .changePassword(isEnabled: true)))
    }

    @Test(arguments: notConnectedStates)
    func `unregister and change password are disabled while not connected`(state: AccountService.ConnectionState?) {
        let buttons = AccountDetailDisplay.bottomButtons(state, signInMethod: .password)

        #expect(buttons == .init(isUnregisterEnabled: false, trailing: .changePassword(isEnabled: false)))
    }

    @Test(arguments: [connected, .disconnected])
    func `a browser account shows Sign In with Browser in any state`(state: AccountService.ConnectionState) {
        let buttons = AccountDetailDisplay.bottomButtons(state, signInMethod: .browser)

        #expect(buttons.trailing == .signInWithBrowser)
    }
}
