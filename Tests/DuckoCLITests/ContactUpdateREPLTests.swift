import DuckoCore
import DuckoTestSupport
import DuckoXMPP
import Foundation
import Testing
@testable import DuckoCLI

struct ContactUpdateREPLTests {
    private static let bob = Contact(
        id: UUID(), accountID: UUID(), jid: BareJID(localPart: "bob", domainPart: "example.com")!, name: "Bob", localAlias: "Bobby",
        subscription: .both, groups: ["Friends", "Family"], isBlocked: false, createdAt: Date()
    )

    @Test func `rename sets the trimmed name, keeps the groups and clears the alias`() {
        let request = ContactUpdateRequest(contact: Self.bob, value: "  Robert Smith ", renaming: true)

        #expect(request.name == "Robert Smith")
        #expect(request.groups == ["Friends", "Family"])
        #expect(request.clearsAlias)
    }

    @Test(arguments: ["", "   "])
    func `rename without a name clears it`(value: String) {
        let request = ContactUpdateRequest(contact: Self.bob, value: value, renaming: true)

        #expect(request.name == nil)
        #expect(request.groups == ["Friends", "Family"])
        #expect(request.clearsAlias)
    }

    @Test func `group sets the only group and keeps the name and alias`() {
        let request = ContactUpdateRequest(contact: Self.bob, value: " Work ", renaming: false)

        #expect(request.name == "Bob")
        #expect(request.groups == ["Work"])
        #expect(!request.clearsAlias)
    }

    @Test(arguments: ["", "   "])
    func `group without a name clears the groups`(value: String) {
        let request = ContactUpdateRequest(contact: Self.bob, value: value, renaming: false)

        #expect(request.name == "Bob")
        #expect(request.groups.isEmpty)
        #expect(!request.clearsAlias)
    }

    @MainActor
    @Test(arguments: [true, false])
    func `an address not in the roster is refused`(renaming: Bool) async throws {
        let environment = AppEnvironment(store: MockPersistenceStore(), transcripts: MockTranscriptStore(), credentialStore: NullCredentialStore())
        let accountID = try await environment.accountService.createAccount(jidString: "alice@example.com", host: "example.com", port: 5222)
        let context = try REPLContext(
            formatter: PlainFormatter(), environment: environment, accountID: accountID, accountJID: #require(BareJID.parse("alice@example.com"))
        )

        let line = await contactUpdateREPLLine("bob@example.com Robert", context: context, renaming: renaming)

        #expect(line == PlainFormatter().formatError(CLIError.notInRoster("bob@example.com")))
    }
}
