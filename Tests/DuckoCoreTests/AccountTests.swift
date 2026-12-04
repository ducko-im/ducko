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

    @Test(arguments: [("Work", "Work"), (nil, "alice@example.com"), ("", "alice@example.com"), ("  \n", "alice@example.com")])
    func `displayTitle is the set name, else the full JID`(displayName: String?, title: String) throws {
        #expect(try account(displayName: displayName).displayTitle == title)
    }
}
