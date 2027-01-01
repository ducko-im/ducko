import DuckoCore
import Foundation
import Testing
@testable import DuckoUI

/// Text that a link or a failed send puts into the message field, and requests for the New Chat sheet.
extension ChatContainerStateTests {
    @Test func `a draft a chat is opened with fills an empty message field and leaves the user's own text alone`() async throws {
        let fixture = try await Self.makeFixture()
        let container = fixture.container
        let id = fixture.accountID
        let bob = key("bob@example.com", id)

        container.open("bob@example.com", accountID: id, draft: RedactedText("Hello"))
        #expect(container.state(for: bob)?.draftText == "Hello")

        container.state(for: bob)?.draftText = "half-typed"
        container.open("carol@example.com", accountID: id)
        container.open("bob@example.com", accountID: id, draft: RedactedText("Hello"))
        #expect(container.selectedKey == bob)
        #expect(container.state(for: bob)?.draftText == "half-typed")

        container.state(for: bob)?.draftText = ""
        container.open("bob@example.com", accountID: id)
        #expect(container.state(for: bob)?.draftText == "")
    }

    @Test(arguments: [false, true])
    func `a draft survives the last session's tabs coming back before or after it`(opensFirst: Bool) async throws {
        let fixture = try await Self.makeFixture()
        let id = fixture.accountID
        fixture.container.open("bob@example.com", accountID: id)
        fixture.container.open("carol@example.com", accountID: id)

        let relaunched = fixture.relaunched()
        if !opensFirst { _ = relaunched.restoreTabs() }
        relaunched.open("bob@example.com", accountID: id, draft: RedactedText("Hello"))
        if opensFirst { _ = relaunched.restoreTabs() }

        #expect(relaunched.selectedKey == key("bob@example.com", id))
        #expect(relaunched.orderedTabs.count == 2)
        #expect(relaunched.state(for: key("bob@example.com", id))?.draftText == "Hello")
    }

    @Test func `a draft for a chat opened in the background leaves the selected tab alone`() async throws {
        let fixture = try await Self.makeFixture()
        let container = fixture.container
        let id = fixture.accountID
        container.open("bob@example.com", accountID: id)

        container.openInBackground("carol@example.com", accountID: id, draft: RedactedText("Hello"))
        #expect(container.selectedKey == key("bob@example.com", id))
        #expect(container.state(for: key("carol@example.com", id))?.draftText == "Hello")

        // The tab is open already now, under the address's usual spelling.
        container.openInBackground("Carol@Example.com", accountID: id, draft: RedactedText("Again"))
        #expect(container.state(for: key("carol@example.com", id))?.draftText == "Hello")
        container.state(for: key("carol@example.com", id))?.draftText = ""
        container.openInBackground("Carol@Example.com", accountID: id, draft: RedactedText("Again"))
        #expect(container.state(for: key("carol@example.com", id))?.draftText == "Again")
        #expect(container.orderedTabs.count == 2)
        #expect(container.selectedKey == key("bob@example.com", id))
    }

    @Test func `a text sent before the chat has loaded goes back to the message field`() async throws {
        let windowState = try await ChatWindowFixture.make(loads: false).windowState
        windowState.draftText = "Hello"

        await windowState.submit("Hello").value

        #expect(windowState.draftText == "Hello")
    }

    @Test func `a New Chat request replaces the sheet that is up, and the menu command keeps it`() async throws {
        let container = try await Self.makeFixture().container
        container.newChat()
        let empty = try #require(container.newChatRequest)
        #expect(empty.address.isEmpty)

        container.newChat(address: "bob@example.com", draft: RedactedText("Hello"))
        let filledIn = try #require(container.newChatRequest)
        #expect(filledIn.id != empty.id)
        #expect(filledIn.address == "bob@example.com")
        #expect(filledIn.draft == RedactedText("Hello"))
        #expect(!String(reflecting: filledIn).contains("Hello"))

        container.newChat()
        #expect(container.newChatRequest?.id == filledIn.id)
    }
}
