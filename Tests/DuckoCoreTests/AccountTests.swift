import DuckoXMPP
import Foundation
import Testing
@testable import DuckoCore

struct AccountTests {
    private func account(displayName: String?) throws -> Account {
        try Account(
            id: UUID(), jid: #require(BareJID.parse("alice@example.com")), displayName: displayName,
            isEnabled: true, connectOnLaunch: false, createdAt: Date()
        )
    }

    @Test(arguments: ["Work\nHome", "Work\u{2028}Home", " Work  Home "])
    func `the set name reads on one line`(displayName: String) throws {
        let account = try account(displayName: displayName)

        #expect(account.nameIfSet == "Work Home")
        #expect(account.displayTitle == "Work Home")
        #expect(account.displayName == displayName)
    }

    @Test(arguments: [nil, "", "  \n"])
    func `a missing or blank name counts as none, and the title is the full JID`(displayName: String?) throws {
        let account = try account(displayName: displayName)

        #expect(account.nameIfSet == nil)
        #expect(account.displayTitle == "alice@example.com")
    }
}
