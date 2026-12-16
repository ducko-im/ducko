import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

struct UpdateReadbackCase: Sendable, CustomTestStringConvertible {
    let requestedName: String?
    var requestedGroups: [String] = []
    let readbackItem: String
    let clearsAlias: Bool
    let expectedStatus: RosterCommandOutcome.LocalStatus
    let expectedDisplayName: String

    var testDescription: String {
        "name: \(requestedName ?? "none"), groups: \(requestedGroups), read back: \(readbackItem), clears alias: \(clearsAlias)"
    }
}

extension RosterServiceTests {
    @MainActor
    struct UpdateContact {
        private static let bobItem = "<item jid='bob@example.com' subscription='both' name='Bob'><group>Friends</group></item>"

        private func connectWithAlias(_ fixture: RosterCommandFixture) async throws -> Contact {
            try await fixture.connect(items: Self.bobItem)
            let contact = try #require(fixture.roster.contact(jidString: "bob@example.com", accountID: fixture.accountID))
            try await fixture.store.updateContactIfExists(contact.id, accountID: fixture.accountID, update: .alias("Bobby"))
            try await fixture.roster.loadContacts(for: fixture.accountID)
            return contact
        }

        private func sentStanzas(_ fixture: RosterCommandFixture) async -> [String] {
            await fixture.transport.sentBytes.map { String(decoding: $0, as: UTF8.self) }
        }

        @Test
        func `an update sends the name and group without asking for status`() async throws {
            let fixture = RosterCommandFixture()
            try await fixture.connect(items: Self.bobItem)
            let contact = try #require(fixture.roster.contact(jidString: "bob@example.com", accountID: fixture.accountID))

            let command = Task {
                try await fixture.roster.updateContact(contact, name: "Robert", groups: ["Work"], clearsAlias: false, accountID: fixture.accountID)
            }
            let set = try await fixture.nextIQ(type: "set")
            await fixture.reply(to: set)
            let readback = try await fixture.nextIQ(type: "get")
            await fixture.reply(to: readback, contents: "<query xmlns='jabber:iq:roster'><item jid='bob@example.com' subscription='both' name='Robert'><group>Work</group></item></query>")
            let outcome = try await command.value

            #expect(set.contains("name=\"Robert\""))
            #expect(set.contains("<group>Work</group>"))
            #expect(outcome.operation == .update)
            #expect(outcome.localStatus == .synchronized)
            #expect(outcome.subscriptionStatus == .notRequested)
            #expect(await !sentStanzas(fixture).contains { $0.contains("type=\"subscribe\"") })
            await fixture.close()
        }

        nonisolated static let readbacks: [UpdateReadbackCase] = [
            UpdateReadbackCase(requestedName: "Robert", readbackItem: "<item jid='bob@example.com' subscription='both' name='Robert'/>", clearsAlias: true, expectedStatus: .synchronized, expectedDisplayName: "Robert"),
            UpdateReadbackCase(requestedName: "Robert", readbackItem: "<item jid='bob@example.com' subscription='both' name='Robert'/>", clearsAlias: false, expectedStatus: .synchronized, expectedDisplayName: "Bobby"),
            UpdateReadbackCase(requestedName: "Robert", readbackItem: "<item jid='bob@example.com' subscription='both' name='Rob'/>", clearsAlias: true, expectedStatus: .different, expectedDisplayName: "Bobby"),
            UpdateReadbackCase(requestedName: nil, readbackItem: "<item jid='bob@example.com' subscription='both' name='Bob'/>", clearsAlias: true, expectedStatus: .different, expectedDisplayName: "Bobby"),
            UpdateReadbackCase(requestedName: "Robert", requestedGroups: ["Work"], readbackItem: "<item jid='bob@example.com' subscription='both' name='Robert'><group>Friends</group></item>", clearsAlias: true, expectedStatus: .different, expectedDisplayName: "Bobby")
        ]

        @Test(arguments: readbacks)
        func `the alias clears only once the roster matches the update exactly`(_ testCase: UpdateReadbackCase) async throws {
            let fixture = RosterCommandFixture()
            let contact = try await connectWithAlias(fixture)

            let command = Task {
                try await fixture.roster.updateContact(contact, name: testCase.requestedName, groups: testCase.requestedGroups, clearsAlias: testCase.clearsAlias, accountID: fixture.accountID)
            }
            try await fixture.reply(to: fixture.nextIQ(type: "set"))
            let readback = try await fixture.nextIQ(type: "get")
            await fixture.reply(to: readback, contents: "<query xmlns='jabber:iq:roster'>\(testCase.readbackItem)</query>")
            let outcome = try await command.value

            #expect(outcome.localStatus == testCase.expectedStatus)
            #expect(fixture.roster.contact(jidString: "bob@example.com", accountID: fixture.accountID)?.displayName == testCase.expectedDisplayName)
            await fixture.close()
        }

        @Test
        func `a contact replaced before the read-back never matches the update`() async throws {
            let fixture = RosterCommandFixture()
            try await fixture.connect(items: Self.bobItem)
            let contact = try #require(fixture.roster.contact(jidString: "bob@example.com", accountID: fixture.accountID))
            let item = "<item jid='bob@example.com' subscription='both' name='Robert'/>"

            let command = Task {
                try await fixture.roster.updateContact(contact, name: "Robert", groups: [], clearsAlias: true, accountID: fixture.accountID)
            }
            try await fixture.reply(to: fixture.nextIQ(type: "set"))
            let readback = try await fixture.nextIQ(type: "get")
            await fixture.transport.simulateReceive("<iq type='set' id='removed'><query xmlns='jabber:iq:roster' ver='removed'><item jid='bob@example.com' subscription='remove'/></query></iq>")
            try await fixture.waitForApplication(version: "removed")
            await fixture.transport.simulateReceive("<iq type='set' id='readded'><query xmlns='jabber:iq:roster' ver='readded'>\(item)</query></iq>")
            try await fixture.waitForApplication(version: "readded")
            await fixture.reply(to: readback, contents: "<query xmlns='jabber:iq:roster'>\(item)</query>")

            #expect(try await command.value.localStatus == .different)
            await fixture.close()
        }

        @Test(arguments: [false, true])
        func `an update for a contact removed or replaced since editing began sends nothing`(readd: Bool) async throws {
            let fixture = RosterCommandFixture()
            try await fixture.connect(items: Self.bobItem)
            let contact = try #require(fixture.roster.contact(jidString: "bob@example.com", accountID: fixture.accountID))
            await fixture.transport.simulateReceive("<iq type='set' id='removed'><query xmlns='jabber:iq:roster' ver='removed'><item jid='bob@example.com' subscription='remove'/></query></iq>")
            try await fixture.waitForApplication(version: "removed")
            if readd {
                await fixture.transport.simulateReceive("<iq type='set' id='readded'><query xmlns='jabber:iq:roster' ver='readded'>\(Self.bobItem)</query></iq>")
                try await fixture.waitForApplication(version: "readded")
            }

            let error = await #expect(throws: RosterCommandError.self) {
                try await fixture.roster.updateContact(contact, name: "Robert", groups: [], clearsAlias: true, accountID: fixture.accountID)
            }

            // A removed contact and one added again under a new id are refused in their own words.
            let detail = readd ? "The contact was removed or replaced in the meantime. Start the change again" : "The contact was removed in the meantime"
            expectNotSent(error, detail: detail)
            #expect(await !sentStanzas(fixture).contains { $0.contains("type=\"set\"") })
            await fixture.close()
        }

        @Test
        func `an update refuses a roster that holds the saved name with the original groups`() async throws {
            let fixture = RosterCommandFixture()
            try await fixture.connect(items: Self.bobItem)
            let contact = try #require(fixture.roster.contact(jidString: "bob@example.com", accountID: fixture.accountID))
            // Each field matches either the update or the contact as the edit began, but neither one as a pair.
            let item = "<item jid='bob@example.com' subscription='both' name='Rob'><group>Friends</group></item>"
            await fixture.transport.simulateReceive("<iq type='set' id='edited'><query xmlns='jabber:iq:roster' ver='edited'>\(item)</query></iq>")
            try await fixture.waitForApplication(version: "edited")

            let error = await #expect(throws: RosterCommandError.self) {
                try await fixture.roster.updateContact(contact, name: "Rob", groups: ["Work"], clearsAlias: false, accountID: fixture.accountID)
            }

            expectNotSent(error, detail: Self.contactChangedDetail)
            #expect(await !sentStanzas(fixture).contains { $0.contains("type=\"set\"") })
            await fixture.close()
        }

        @Test
        func `an update goes out when another device already saved what it saves`() async throws {
            let fixture = RosterCommandFixture()
            try await fixture.connect(items: Self.bobItem)
            let contact = try #require(fixture.roster.contact(jidString: "bob@example.com", accountID: fixture.accountID))
            let item = "<item jid='bob@example.com' subscription='both' name='Rob'><group>Work</group><group>Friends</group></item>"
            await fixture.transport.simulateReceive("<iq type='set' id='edited'><query xmlns='jabber:iq:roster' ver='edited'>\(item)</query></iq>")
            try await fixture.waitForApplication(version: "edited")

            let command = Task {
                try await fixture.roster.updateContact(contact, name: "Rob", groups: ["Friends", "Work"], clearsAlias: false, accountID: fixture.accountID)
            }
            let set = try await fixture.nextIQ(type: "set")
            await fixture.reply(to: set)
            let readback = try await fixture.nextIQ(type: "get")
            await fixture.reply(to: readback, contents: "<query xmlns='jabber:iq:roster'>\(item)</query>")

            #expect(set.contains("name=\"Rob\""))
            #expect(try await command.value.localStatus == .synchronized)
            await fixture.close()
        }

        @Test(arguments: [
            ("<item jid='bob@example.com' subscription='both' name='Bob'><group>Work</group></item>", true),
            ("<item jid='bob@example.com' subscription='both' name='Robert'><group>Friends</group></item>", true),
            // The name already matches the update, but the groups match neither the update nor the contact as it began.
            ("<item jid='bob@example.com' subscription='both' name='Rob'><group>Work</group></item>", true),
            ("<item jid='bob@example.com' subscription='to' name='Bob'><group>Friends</group></item>", false)
        ])
        func `an update refuses once another device changed the contact's name or groups, not their subscription`(item: String, refuses: Bool) async throws {
            let fixture = RosterCommandFixture()
            try await fixture.connect(items: Self.bobItem)
            let contact = try #require(fixture.roster.contact(jidString: "bob@example.com", accountID: fixture.accountID))
            await fixture.transport.simulateReceive("<iq type='set' id='edited'><query xmlns='jabber:iq:roster' ver='edited'>\(item)</query></iq>")
            try await fixture.waitForApplication(version: "edited")

            if refuses {
                let error = await #expect(throws: RosterCommandError.self) {
                    try await fixture.roster.updateContact(contact, name: "Rob", groups: ["Friends"], clearsAlias: false, accountID: fixture.accountID)
                }
                expectNotSent(error, detail: Self.contactChangedDetail)
                #expect(await !sentStanzas(fixture).contains { $0.contains("type=\"set\"") })
            } else {
                let command = Task {
                    try await fixture.roster.updateContact(contact, name: "Rob", groups: ["Friends"], clearsAlias: false, accountID: fixture.accountID)
                }
                let set = try await fixture.nextIQ(type: "set")
                await fixture.reply(to: set)
                let readback = try await fixture.nextIQ(type: "get")
                await fixture.reply(to: readback, contents: "<query xmlns='jabber:iq:roster'><item jid='bob@example.com' subscription='to' name='Rob'><group>Friends</group></item></query>")
                #expect(set.contains("name=\"Rob\""))
                #expect(try await command.value.localStatus == .synchronized)
            }
            await fixture.close()
        }

        @Test
        func `an update sends nothing while a roster push waits to be applied`() async throws {
            let fixture = RosterCommandFixture()
            try await fixture.connect(items: Self.bobItem)
            let contact = try #require(fixture.roster.contact(jidString: "bob@example.com", accountID: fixture.accountID))
            let entered = AsyncSemaphore()
            let release = AsyncSemaphore()
            await fixture.store.installRosterApplyGate(entered: entered, release: release)
            await fixture.transport.simulateReceive("<iq type='set' id='removed'><query xmlns='jabber:iq:roster' ver='removed'><item jid='bob@example.com' subscription='remove'/></query></iq>")
            try #require(try await boundedOutcome { await entered.wait() } != nil)
            // The removal is held before it is published, so the contact list still shows Bob as he was.
            #expect(fixture.roster.contact(jidString: "bob@example.com", accountID: fixture.accountID)?.id == contact.id)

            let error = await #expect(throws: RosterCommandError.self) {
                try await fixture.roster.updateContact(contact, name: "Robert", groups: ["Friends"], clearsAlias: false, accountID: fixture.accountID)
            }

            expectNotSent(error, detail: "The contact list is still syncing. Try again in a moment")
            #expect(await !sentStanzas(fixture).contains { $0.contains("type=\"set\"") })
            await release.signal()
            try await fixture.waitForApplication(version: "removed")
            await fixture.close()
        }

        @Test
        func `an update sends nothing while roster recovery runs`() async throws {
            let fixture = RosterCommandFixture()
            try await fixture.connect(items: Self.bobItem)
            let contact = try #require(fixture.roster.contact(jidString: "bob@example.com", accountID: fixture.accountID))
            await fixture.store.failNextRosterApplications()
            await fixture.transport.simulateReceive("<iq type='set' id='failed'><query xmlns='jabber:iq:roster' ver='failed'><item jid='carol@example.com'/></query></iq>")
            // The recovery query stays unanswered, so recovery is still running when the update is asked for.
            let recovery = try await fixture.nextIQ(type: "get")

            let error = await #expect(throws: RosterCommandError.self) {
                try await fixture.roster.updateContact(contact, name: "Robert", groups: ["Friends"], clearsAlias: false, accountID: fixture.accountID)
            }

            expectNotSent(error, detail: "The contact list is still syncing. Try again in a moment")
            #expect(await !sentStanzas(fixture).contains { $0.contains("type=\"set\"") })
            await fixture.reply(to: recovery, contents: "<query xmlns='jabber:iq:roster' ver='repaired'>\(Self.bobItem)</query>")
            try await fixture.waitForApplication(version: "repaired")
            await fixture.close()
        }

        @Test
        func `an update sends nothing once contacts could not be synchronized`() async throws {
            let fixture = RosterCommandFixture()
            try await fixture.connect(items: Self.bobItem)
            let contact = try #require(fixture.roster.contact(jidString: "bob@example.com", accountID: fixture.accountID))
            await fixture.store.failNextRosterApplications()
            await fixture.transport.simulateReceive("<iq type='set' id='failed'><query xmlns='jabber:iq:roster' ver='failed'><item jid='carol@example.com'/></query></iq>")
            let recovery = try await fixture.nextIQ(type: "get")
            let synchronization = Task { try await fixture.roster.synchronizeRoster(accountID: fixture.accountID) }
            await fixture.reply(to: recovery, contents: "<error type='cancel'><service-unavailable xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></error>", type: "error")
            await #expect(throws: RosterSynchronization.Failure.degraded) { _ = try await synchronization.value }

            let error = await #expect(throws: RosterCommandError.self) {
                try await fixture.roster.updateContact(contact, name: "Robert", groups: ["Friends"], clearsAlias: false, accountID: fixture.accountID)
            }

            expectNotSent(error, detail: "Contacts could not be synchronized. Reconnect to sync them")
            #expect(await !sentStanzas(fixture).contains { $0.contains("type=\"set\"") })
            await fixture.close()
        }

        @Test
        func `an update sends nothing while another update of the same contact is still saving`() async throws {
            let fixture = RosterCommandFixture()
            try await fixture.connect(items: Self.bobItem + "<item jid='carol@example.com' subscription='both'/>")
            let bob = try #require(fixture.roster.contact(jidString: "bob@example.com", accountID: fixture.accountID))
            let carol = try #require(fixture.roster.contact(jidString: "carol@example.com", accountID: fixture.accountID))

            let first = Task {
                try await fixture.roster.updateContact(bob, name: "Bob", groups: ["Work"], clearsAlias: false, accountID: fixture.accountID)
            }
            let set = try await fixture.nextIQ(type: "set")

            let error = await #expect(throws: RosterCommandError.self) {
                try await fixture.roster.updateContact(bob, name: "Bob", groups: ["Family"], clearsAlias: false, accountID: fixture.accountID)
            }
            expectNotSent(error, detail: "A change to this contact is still saving. Try again in a moment")
            // The refused update leaves the first one's claim in place.
            let retryError = await #expect(throws: RosterCommandError.self) {
                try await fixture.roster.updateContact(bob, name: "Bob", groups: ["Family"], clearsAlias: false, accountID: fixture.accountID)
            }
            expectNotSent(retryError, detail: "A change to this contact is still saving. Try again in a moment")
            #expect(await sentStanzas(fixture).filter { $0.contains("type=\"set\"") }.count == 1)

            // Another contact's update goes out meanwhile.
            let other = Task {
                try await fixture.roster.updateContact(carol, name: nil, groups: ["Work"], clearsAlias: false, accountID: fixture.accountID)
            }
            let otherSet = try await fixture.nextIQ(type: "set")
            #expect(otherSet.contains("carol@example.com"))

            await fixture.reply(to: set)
            let readback = try await fixture.nextIQ(type: "get")
            let updatedItems = "<item jid='bob@example.com' subscription='both' name='Bob'><group>Work</group></item><item jid='carol@example.com' subscription='both'><group>Work</group></item>"
            await fixture.reply(to: readback, contents: "<query xmlns='jabber:iq:roster'>\(updatedItems)</query>")
            _ = try await first.value
            await fixture.reply(to: otherSet)
            let otherReadback = try await fixture.nextIQ(type: "get")
            await fixture.reply(to: otherReadback, contents: "<query xmlns='jabber:iq:roster'>\(updatedItems)</query>")
            _ = try await other.value

            // Once the first update is answered, the contact can change again.
            let current = try #require(fixture.roster.contact(jidString: "bob@example.com", accountID: fixture.accountID))
            let again = Task {
                try await fixture.roster.updateContact(current, name: "Bob", groups: ["Family"], clearsAlias: false, accountID: fixture.accountID)
            }
            let againSet = try await fixture.nextIQ(type: "set")
            #expect(againSet.contains("<group>Family</group>"))
            await fixture.reply(to: againSet)
            let againReadback = try await fixture.nextIQ(type: "get")
            await fixture.reply(to: againReadback, contents: "<query xmlns='jabber:iq:roster'><item jid='bob@example.com' subscription='both' name='Bob'><group>Family</group></item></query>")
            _ = try await again.value
            await fixture.close()
        }

        @Test
        func `a rejected update lets the next update of the contact go out`() async throws {
            let fixture = RosterCommandFixture()
            try await fixture.connect(items: Self.bobItem)
            let bob = try #require(fixture.roster.contact(jidString: "bob@example.com", accountID: fixture.accountID))

            let first = Task {
                try await fixture.roster.updateContact(bob, name: "Bob", groups: ["Work"], clearsAlias: false, accountID: fixture.accountID)
            }
            let set = try await fixture.nextIQ(type: "set")
            await fixture.reply(to: set, contents: "<error type='cancel'><not-allowed xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></error>", type: "error")
            let error = await #expect(throws: RosterCommandError.self) { try await first.value }
            #expect(error?.status == .rejected)

            let again = Task {
                try await fixture.roster.updateContact(bob, name: "Bob", groups: ["Family"], clearsAlias: false, accountID: fixture.accountID)
            }
            let againSet = try await fixture.nextIQ(type: "set")
            #expect(againSet.contains("<group>Family</group>"))
            await fixture.reply(to: againSet)
            let readback = try await fixture.nextIQ(type: "get")
            await fixture.reply(to: readback, contents: "<query xmlns='jabber:iq:roster'><item jid='bob@example.com' subscription='both' name='Bob'><group>Family</group></item></query>")
            _ = try await again.value
            await fixture.close()
        }

        private static let contactChangedDetail = "The contact changed in the meantime. Check it and try again"

        private func expectNotSent(_ error: RosterCommandError?, detail: String, sourceLocation: SourceLocation = #_sourceLocation) {
            #expect(error?.operation == .update, sourceLocation: sourceLocation)
            #expect(error?.status == .notSent, sourceLocation: sourceLocation)
            #expect(error?.detail == detail, sourceLocation: sourceLocation)
        }

        @Test(arguments: [
            ("<item jid='bob@example.com'><group>work</group></item><item jid='carol@example.com'><group>Friends</group><group>work</group></item><item jid='dave@example.com'/>", ["Friends", "work"]),
            ("<item jid='bob@example.com'><group>Ungrouped</group></item><item jid='dave@example.com'/>", ["Ungrouped"])
        ])
        func `group names come from the contacts, not the contact list sections`(items: String, expected: [String]) async throws {
            let fixture = RosterCommandFixture()
            try await fixture.connect(items: items)

            #expect(fixture.roster.groupNames(for: fixture.accountID) == expected)
            await fixture.close()
        }
    }
}
