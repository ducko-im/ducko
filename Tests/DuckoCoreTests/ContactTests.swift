import DuckoXMPP
import Foundation
import Testing
@testable import DuckoCore

struct ContactTests {
    private func contact(localAlias: String?, name: String?) throws -> Contact {
        try Contact(
            id: UUID(), accountID: UUID(), jid: #require(BareJID.parse("bob@example.com")), name: name, localAlias: localAlias,
            subscription: .both, groups: [], isBlocked: false, createdAt: Date()
        )
    }

    @Test(arguments: [
        ("Alias", "Roster", "Alias"),
        (nil, "Roster", "Roster"),
        ("", "Roster", "Roster"),
        (" \n", "Roster", "Roster")
    ])
    func `a contact goes by the private alias, else the roster name`(localAlias: String?, name: String?, expected: String) throws {
        let contact = try contact(localAlias: localAlias, name: name)

        #expect(contact.nameIfSet == expected)
        #expect(contact.displayName == expected)
    }

    @Test(arguments: [(nil, nil), ("", " "), ("\n", "\u{2028}")] as [(String?, String?)])
    func `a contact whose names are missing or blank goes by the full address`(localAlias: String?, name: String?) throws {
        let contact = try contact(localAlias: localAlias, name: name)

        #expect(contact.nameIfSet == nil)
        #expect(contact.displayName == "bob@example.com")
    }

    @Test(arguments: ["\n", "\u{2028}"])
    func `a contact's name is on one line while the stored names keep their line breaks`(lineBreak: String) throws {
        let raw = "Bob\(lineBreak)Builder"
        let aliased = try contact(localAlias: raw, name: nil)
        let named = try contact(localAlias: nil, name: raw)

        #expect(aliased.displayName == "Bob Builder")
        #expect(named.displayName == "Bob Builder")
        #expect(aliased.localAlias == raw)
        #expect(named.name == raw)
    }
}
