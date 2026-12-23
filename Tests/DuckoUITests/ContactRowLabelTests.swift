import DuckoCore
import DuckoTestSupport
import DuckoXMPP
import Foundation
import SwiftUI
import Testing
@testable import DuckoUI

/// How a contact row shares a narrow width between the contact's name and the account label.
@MainActor
struct ContactRowLabelTests {
    /// Unlike a chat tab, the row gives its name priority over the label. A name cut off would hide that its last
    /// letter differs.
    @Test(arguments: [180, 220])
    func `a narrow row shortens its account label before the contact's name`(width: CGFloat) async throws {
        let (environment, contacts) = try await Self.contactOnTwoAccounts()
        var contact = try #require(contacts.first)
        let pictures = try ["Alice Longname", "Alice Longnamx"].map { name in
            contact.name = name
            return try Self.picture(of: contact, width: width, in: environment)
        }

        #expect(pictures[0] != pictures[1])
    }

    /// The rows of one contact differ in nothing but the account label, which starts differently for each account.
    @Test(arguments: [180, 220])
    func `a narrow row still shows its account label`(width: CGFloat) async throws {
        let (environment, contacts) = try await Self.contactOnTwoAccounts()

        let pictures = try contacts.map { try Self.picture(of: $0, width: width, in: environment) }

        #expect(pictures[0] != pictures[1])
    }

    private static func contactOnTwoAccounts() async throws -> (environment: AppEnvironment, contacts: [Contact]) {
        let store = MockPersistenceStore()
        var contacts: [Contact] = []
        for jid in ["first-long-account@example.com", "second-long-account@example.com"] {
            let account = try Account(id: UUID(), jid: #require(BareJID.parse(jid)), isEnabled: true, connectOnLaunch: false, createdAt: Date())
            await store.addAccount(account)
            var contact = try Contact(
                id: UUID(), accountID: account.id, jid: #require(BareJID.parse("alice@example.com")), subscription: .both, groups: [],
                isBlocked: false, createdAt: Date()
            )
            contact.name = "Alice"
            try await store.upsertContact(contact)
            contacts.append(contact)
        }
        let environment = AppEnvironment(store: store, transcripts: MockTranscriptStore(), credentialStore: NullCredentialStore())
        try await environment.accountService.loadAccounts()
        for contact in contacts {
            try await environment.rosterService.loadContacts(for: contact.accountID)
        }
        return (environment, contacts)
    }

    private static func picture(of contact: Contact, width: CGFloat, in environment: AppEnvironment) throws -> Picture {
        try DuckoUITests.picture(of: ContactRow(contact: contact, isCompact: false).environment(environment).frame(width: width))
    }
}
