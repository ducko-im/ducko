import DuckoCore
import Foundation
import Testing
@testable import DuckoCLI

struct AddressArgumentTests {
    @Test(arguments: ["xmpp:Room@conference.example.com/nick?join;password=a%20b", "XMPP:room@conference.example.com?join;password=a%20b"])
    func `a link gives its bare address and what it carries`(link: String) throws {
        let argument = try AddressArgument(link, acceptsResource: true)

        #expect(argument.jid.description == "room@conference.example.com")
        #expect(argument.password?.text == "a b")
        #expect(argument.name == nil && argument.group == nil)
    }

    @Test func `a link to add a contact gives its name and group`() throws {
        let argument = try AddressArgument("xmpp:bob@example.com?roster;name=Bob%20Smith;group=Friends")

        #expect(argument.jid.description == "bob@example.com")
        #expect(argument.name == "Bob Smith" && argument.group == "Friends")
        #expect(argument.password == nil)
    }

    @Test(arguments: [("bob@example.com", false), ("example.com", false), ("bob@example.com", true), ("bob@example.com/phone", true)])
    func `a typed address is taken as typed`(address: String, acceptsResource: Bool) throws {
        #expect(try AddressArgument(address, acceptsResource: acceptsResource).jid.description == address)
    }

    @Test(arguments: [
        ("xmpp:example.org?join;password=secret", "xmpp:example.org"),
        // The combining mark makes one `Character` of itself and the question mark.
        ("xmpp:example.org?\u{301}join;password=secret", "xmpp:example.org"),
        ("xmpp:", "xmpp:"),
        ("bob@example.com/phone", "bob@example.com/phone"),
        ("not a jid@@", "not a jid@@")
    ])
    func `an unusable argument is refused, a link by what comes before its query`(argument: String, shown: String) {
        let error = #expect(throws: CLIError.self) { try AddressArgument(argument) }
        #expect(error?.localizedDescription == "Invalid JID: \(shown)")
    }
}
