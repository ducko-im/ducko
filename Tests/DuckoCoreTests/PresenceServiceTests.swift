import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

private let testAccountID = UUID()
private let contactJID = BareJID(localPart: "contact", domainPart: "example.com")!

private func makePresence(
    show: XMPPPresence.Show? = nil, type: XMPPPresence.PresenceType? = nil, status: String? = nil, priority: Int? = nil,
    idleSince: String? = nil
) -> XMPPPresence {
    var presence = XMPPPresence(type: type)
    presence.show = show
    presence.status = status
    if let priority { presence.priority = priority }
    presence.idleSince = idleSince
    return presence
}

/// Delivers one presence stanza from the contact's client named `resource`.
@MainActor
private func deliver(
    _ presence: XMPPPresence, from resource: String, of jid: BareJID = contactJID, to service: PresenceService
) async throws {
    let from = try JID.full(#require(FullJID(bareJID: jid, resourcePart: resource)))
    await service.handleEvent(.presenceUpdated(from: from, presence: presence), accountID: testAccountID)
}

// MARK: - Tests

enum PresenceServiceTests {
    struct StatusOptions {
        @Test func `selectableCases excludes offline in canonical order`() {
            #expect(PresenceService.PresenceStatus.selectableCases == [.available, .away, .xa, .dnd])
        }

        @Test func `allCases is the full canonical order including offline`() {
            #expect(PresenceService.PresenceStatus.allCases == [.available, .away, .xa, .dnd, .offline])
        }
    }

    @MainActor
    struct DisplayedPresence {
        @Test
        func `A disconnected account reads offline whatever status was picked`() {
            let service = makePresenceService()
            service.myPresence = .available
            service.myStatusMessage = "Ready"

            #expect(service.displayedPresence(for: testAccountID).status == .offline)
            #expect(service.displayedPresence(for: testAccountID).message == nil)
        }

        @Test
        func `No account at all reads offline`() {
            let service = makePresenceService()
            service.myPresence = .away

            #expect(service.displayedPresence(for: nil).status == .offline)
        }

        @Test
        func `A connected account reads its own override, and only a disconnected one falls back`() async throws {
            let fixture = try await makeTwoConnectedAccounts()
            let service = fixture.presenceService

            await service.applyAccountPresence(.dnd, message: "busy", accountID: fixture.bobID, connect: { _ in }, disconnect: { _ in })

            #expect(service.displayedPresence(for: fixture.bobID).status == .dnd)
            #expect(service.displayedPresence(for: fixture.bobID).message == "busy")

            await fixture.accountService.disconnect(accountID: fixture.bobID)
            #expect(service.displayedPresence(for: fixture.bobID).status == .offline)
            #expect(service.displayedPresence(for: fixture.aliceID).status != .offline)

            await fixture.teardown()
        }
    }

    struct PresenceUpdated {
        @Test
        @MainActor
        func `Presence updated sets contact status`() async throws {
            let service = makePresenceService()

            let presence = makePresence(show: .away)
            let from = try JID.full(#require(FullJID(bareJID: contactJID, resourcePart: "res")))
            await service.handleEvent(.presenceUpdated(from: from, presence: presence), accountID: testAccountID)

            #expect(service.presence(for: contactJID, accountID: testAccountID) == .away)
        }

        @Test
        @MainActor
        func `Unavailable presence sets status to offline`() async throws {
            let service = makePresenceService()

            // First set to available
            let available = makePresence()
            let from = try JID.full(#require(FullJID(bareJID: contactJID, resourcePart: "res")))
            await service.handleEvent(.presenceUpdated(from: from, presence: available), accountID: testAccountID)
            #expect(service.presence(for: contactJID, accountID: testAccountID) == .available)

            // Then unavailable — entry is removed (absent means offline)
            let unavailable = makePresence(type: .unavailable)
            await service.handleEvent(.presenceUpdated(from: from, presence: unavailable), accountID: testAccountID)
            #expect(service.presence(for: contactJID, accountID: testAccountID) == nil)
        }

        @Test(
            arguments: [
                (XMPPPresence.Show.chat, PresenceService.PresenceStatus.available),
                (XMPPPresence.Show.away, PresenceService.PresenceStatus.away),
                (XMPPPresence.Show.xa, PresenceService.PresenceStatus.xa),
                (XMPPPresence.Show.dnd, PresenceService.PresenceStatus.dnd)
            ] as [(XMPPPresence.Show, PresenceService.PresenceStatus)]
        )
        @MainActor
        func `Show values map correctly`(show: XMPPPresence.Show, expected: PresenceService.PresenceStatus) async throws {
            let service = makePresenceService()

            let presence = makePresence(show: show)
            let from = try JID.full(#require(FullJID(bareJID: contactJID, resourcePart: "res")))
            await service.handleEvent(.presenceUpdated(from: from, presence: presence), accountID: testAccountID)

            #expect(service.presence(for: contactJID, accountID: testAccountID) == expected)
        }
    }

    struct PeerStatusMessages {
        @Test
        @MainActor
        func `Custom status text is captured and trimmed`() async throws {
            let service = makePresenceService()
            let from = try JID.full(#require(FullJID(bareJID: contactJID, resourcePart: "res")))

            await service.handleEvent(
                .presenceUpdated(from: from, presence: makePresence(show: .away, status: "  Out to lunch  ")),
                accountID: testAccountID
            )

            #expect(service.statusMessage(for: contactJID) == "Out to lunch")
            #expect(service.statusMessage(for: contactJID, accountID: testAccountID) == "Out to lunch")
        }

        @Test
        @MainActor
        func `Returning to plain available clears the stale status`() async throws {
            let service = makePresenceService()
            let from = try JID.full(#require(FullJID(bareJID: contactJID, resourcePart: "res")))

            await service.handleEvent(
                .presenceUpdated(from: from, presence: makePresence(status: "Busy")),
                accountID: testAccountID
            )
            try #require(service.statusMessage(for: contactJID) == "Busy")

            // Plain available with no status text must drop the prior custom status.
            await service.handleEvent(
                .presenceUpdated(from: from, presence: makePresence()),
                accountID: testAccountID
            )
            #expect(service.statusMessage(for: contactJID) == nil)
        }

        @Test
        @MainActor
        func `Whitespace-only status clears the entry`() async throws {
            let service = makePresenceService()
            let from = try JID.full(#require(FullJID(bareJID: contactJID, resourcePart: "res")))

            await service.handleEvent(
                .presenceUpdated(from: from, presence: makePresence(status: "Here")),
                accountID: testAccountID
            )
            try #require(service.statusMessage(for: contactJID) == "Here")

            await service.handleEvent(
                .presenceUpdated(from: from, presence: makePresence(status: "   ")),
                accountID: testAccountID
            )
            #expect(service.statusMessage(for: contactJID) == nil)
        }

        @Test
        @MainActor
        func `Going offline clears the status even with status text present`() async throws {
            let service = makePresenceService()
            let from = try JID.full(#require(FullJID(bareJID: contactJID, resourcePart: "res")))

            await service.handleEvent(
                .presenceUpdated(from: from, presence: makePresence(status: "Away a while")),
                accountID: testAccountID
            )
            try #require(service.statusMessage(for: contactJID) == "Away a while")

            // Some servers send a status on the unavailable stanza; offline must still clear it.
            await service.handleEvent(
                .presenceUpdated(from: from, presence: makePresence(type: .unavailable, status: "Away a while")),
                accountID: testAccountID
            )
            #expect(service.statusMessage(for: contactJID) == nil)
        }

        @Test
        @MainActor
        func `Disconnect clears captured status messages for the account`() async throws {
            let service = makePresenceService()
            let from = try JID.full(#require(FullJID(bareJID: contactJID, resourcePart: "res")))

            await service.handleEvent(
                .presenceUpdated(from: from, presence: makePresence(status: "Working")),
                accountID: testAccountID
            )
            try #require(service.statusMessage(for: contactJID, accountID: testAccountID) != nil)

            await service.handleEvent(.disconnected(.requested), accountID: testAccountID)
            #expect(service.statusMessage(for: contactJID, accountID: testAccountID) == nil)
        }
    }

    @MainActor
    struct ContactSessions {
        @Test
        func `A contact's online sessions are listed the one it shows first, down to the least available`() async throws {
            let service = makePresenceService()
            try await deliver(makePresence(show: .dnd), from: "desk", to: service)
            try await deliver(makePresence(show: .away), from: "phone", to: service)
            try await deliver(makePresence(priority: 5), from: "tablet", to: service)
            try await deliver(makePresence(), from: "laptop", to: service)
            try await deliver(makePresence(), from: "archive", to: service)
            try await deliver(makePresence(type: .unavailable), from: "gone", to: service)

            let resources = service.onlineResources(ofJIDString: contactJID.description, accountID: testAccountID)

            // Highest priority first, then by availability, then by name.
            #expect(resources == ["tablet", "archive", "laptop", "phone", "desk"])
        }

        @Test
        func `A contact stays online until its last session goes`() async throws {
            let service = makePresenceService()
            try await deliver(makePresence(), from: "laptop", to: service)
            try await deliver(makePresence(show: .away), from: "phone", to: service)

            try await deliver(makePresence(type: .unavailable), from: "laptop", to: service)
            #expect(service.presence(for: contactJID, accountID: testAccountID) == .away)

            try await deliver(makePresence(type: .unavailable), from: "phone", to: service)
            #expect(service.presence(for: contactJID, accountID: testAccountID) == nil)
        }

        @Test(arguments: ["2026-12-29T10:00:00Z", "2026-12-29T12:00:00.250+02:00"])
        func `A contact shows since when they are idle until they are back`(since: String) async throws {
            let service = makePresenceService()
            try await deliver(makePresence(show: .dnd), from: "desk", to: service)
            #expect(service.idleSince(for: contactJID, accountID: testAccountID) == nil)

            try await deliver(makePresence(show: .dnd, idleSince: since), from: "desk", to: service)
            let idleSince = try #require(service.idleSince(for: contactJID, accountID: testAccountID))
            #expect(Int(idleSince.timeIntervalSince1970) == 1_798_538_400)

            try await deliver(makePresence(show: .dnd), from: "desk", to: service)
            #expect(service.idleSince(for: contactJID, accountID: testAccountID) == nil)
        }

        @Test
        func `The idle time is the one of the session whose status shows`() async throws {
            let service = makePresenceService()
            try await deliver(makePresence(priority: 5), from: "phone", to: service)
            try await deliver(makePresence(idleSince: "2026-12-29T10:00:00Z"), from: "desk", to: service)
            #expect(service.idleSince(for: contactJID, accountID: testAccountID) == nil)

            try await deliver(makePresence(type: .unavailable), from: "phone", to: service)
            #expect(service.idleSince(for: contactJID, accountID: testAccountID) != nil)
        }

        @Test
        func `An idle time in the future counts as now`() async throws {
            let service = makePresenceService()
            try await deliver(makePresence(idleSince: "2999-01-01T00:00:00Z"), from: "desk", to: service)

            let idleSince = try #require(service.idleSince(for: contactJID, accountID: testAccountID))
            #expect(idleSince <= Date())
        }

        @Test
        func `A room's occupants are not kept as sessions of a contact`() async throws {
            let service = makePresenceService()
            var wentOffline: [BareJID] = []
            service.onContactWentOffline = { jid, _ in wentOffline.append(jid) }
            let room = try #require(BareJID.parse("room@conference.example.com"))
            var joined = makePresence()
            joined.element.addChild(DuckoXMPP.XMLElement(name: "x", namespace: XMPPNamespaces.mucUser))
            var left = makePresence(type: .unavailable)
            left.element.addChild(DuckoXMPP.XMLElement(name: "x", namespace: XMPPNamespaces.mucUser))

            try await deliver(joined, from: "carol", of: room, to: service)
            #expect(service.onlineResources(of: room, accountID: testAccountID).isEmpty)
            #expect(service.presence(for: room, accountID: testAccountID) == nil)

            try await deliver(left, from: "carol", of: room, to: service)
            #expect(wentOffline.isEmpty)
        }

        @Test
        func `Only the last session going offline is reported`() async throws {
            let service = makePresenceService()
            var wentOffline: [BareJID] = []
            service.onContactWentOffline = { jid, _ in wentOffline.append(jid) }
            try await deliver(makePresence(), from: "laptop", to: service)
            try await deliver(makePresence(), from: "phone", to: service)

            try await deliver(makePresence(type: .unavailable), from: "laptop", to: service)
            #expect(wentOffline.isEmpty)

            try await deliver(makePresence(type: .unavailable), from: "phone", to: service)
            #expect(wentOffline == [contactJID])
        }

        /// On sign-in the server answers for contacts that are offline, which is no session ending.
        @Test
        func `An offline notice for a contact with no session is not reported`() async {
            let service = makePresenceService()
            var wentOffline: [BareJID] = []
            service.onContactWentOffline = { jid, _ in wentOffline.append(jid) }

            await service.handleEvent(.presenceUpdated(from: .bare(contactJID), presence: makePresence(type: .unavailable)), accountID: testAccountID)

            #expect(wentOffline.isEmpty)
        }

        @Test
        func `The highest-priority session decides what a contact shows`() async throws {
            let service = makePresenceService()
            try await deliver(makePresence(show: .dnd, status: "In a call", priority: 5), from: "laptop", to: service)
            try await deliver(makePresence(priority: 0), from: "phone", to: service)

            #expect(service.presence(for: contactJID, accountID: testAccountID) == .dnd)
            #expect(service.statusMessage(for: contactJID, accountID: testAccountID) == "In a call")
        }

        @Test
        func `Sessions of equal priority show the most available one`() async throws {
            let service = makePresenceService()
            try await deliver(makePresence(show: .xa), from: "laptop", to: service)
            try await deliver(makePresence(show: .away), from: "phone", to: service)

            #expect(service.presence(for: contactJID, accountID: testAccountID) == .away)
        }

        @Test
        func `Unavailable from the bare JID takes every session offline`() async throws {
            let service = makePresenceService()
            try await deliver(makePresence(), from: "laptop", to: service)
            try await deliver(makePresence(), from: "phone", to: service)

            await service.handleEvent(.presenceUpdated(from: .bare(contactJID), presence: makePresence(type: .unavailable)), accountID: testAccountID)

            #expect(service.presence(for: contactJID, accountID: testAccountID) == nil)
        }
    }

    @MainActor
    struct StreamResumption {
        private let ownJID = FullJID(bareJID: BareJID(localPart: "me", domainPart: "example.com")!, resourcePart: "ducko")!
        private let otherJID = BareJID(localPart: "other", domainPart: "example.com")!

        /// Two contacts are online and, when `requester` is given, its subscription request is waiting. Then the
        /// connection drops without being asked to.
        private func makeServiceAfterDrop(requestFrom requester: BareJID? = nil) async throws -> PresenceService {
            let service = makePresenceService()
            try await deliver(makePresence(show: .away), from: "res", to: service)
            try await deliver(makePresence(), from: "res", of: otherJID, to: service)
            if let requester {
                await service.handleEvent(.presenceSubscriptionRequest(from: requester), accountID: testAccountID)
            }
            await service.handleEvent(.disconnected(.connectionLost("reset")), accountID: testAccountID)
            return service
        }

        @Test
        func `A resumed stream shows contacts as they were, updated by what was replayed`() async throws {
            let service = try await makeServiceAfterDrop()
            #expect(service.presence(for: contactJID, accountID: testAccountID) == nil)

            // The server replays what was missed, which can arrive before the resume is announced.
            try await deliver(makePresence(type: .unavailable), from: "res", of: otherJID, to: service)
            #expect(service.presence(for: contactJID, accountID: testAccountID) == nil)
            await service.handleEvent(.streamResumed(ownJID), accountID: testAccountID)

            #expect(service.presence(for: contactJID, accountID: testAccountID) == .away)
        }

        @Test
        func `A fresh connect drops the sessions kept from the dropped connection`() async throws {
            let service = try await makeServiceAfterDrop()

            await service.handleEvent(.connected(ownJID), accountID: testAccountID)
            try await deliver(makePresence(), from: "res", of: otherJID, to: service)

            #expect(service.presence(for: otherJID, accountID: testAccountID) == .available)
            #expect(service.presence(for: contactJID, accountID: testAccountID) == nil)
        }

        @Test
        func `A requested disconnect keeps nothing to resume`() async throws {
            let service = makePresenceService()
            try await deliver(makePresence(), from: "res", to: service)

            await service.handleEvent(.disconnected(.requested), accountID: testAccountID)
            await service.handleEvent(.streamResumed(ownJID), accountID: testAccountID)

            #expect(service.presence(for: contactJID, accountID: testAccountID) == nil)
        }

        @Test
        func `A subscription request outlasts a dropped connection and its resumed stream`() async throws {
            let service = try await makeServiceAfterDrop(requestFrom: otherJID)
            #expect(service.pendingSubscriptionRequests(accountID: testAccountID) == [otherJID])

            await service.handleEvent(.streamResumed(ownJID), accountID: testAccountID)

            #expect(service.pendingSubscriptionRequests(accountID: testAccountID) == [otherJID])
        }

        @Test
        func `A fresh connect drops the subscription requests kept from the dropped connection`() async throws {
            let service = try await makeServiceAfterDrop(requestFrom: otherJID)

            await service.handleEvent(.connected(ownJID), accountID: testAccountID)

            #expect(service.pendingSubscriptionRequests(accountID: testAccountID).isEmpty)
        }
    }

    struct SubscriptionRequests {
        @Test
        @MainActor
        func `Subscription request is stored`() async {
            let service = makePresenceService()

            await service.handleEvent(.presenceSubscriptionRequest(from: contactJID), accountID: testAccountID)

            #expect(service.pendingSubscriptionRequests(accountID: testAccountID) == [contactJID])
        }

        @Test
        @MainActor
        func `Duplicate subscription request is not stored twice`() async {
            let service = makePresenceService()

            await service.handleEvent(.presenceSubscriptionRequest(from: contactJID), accountID: testAccountID)
            await service.handleEvent(.presenceSubscriptionRequest(from: contactJID), accountID: testAccountID)

            #expect(service.pendingSubscriptionRequests(accountID: testAccountID).count == 1)
        }
    }

    struct RemoveSubscriptionRequest {
        @Test
        @MainActor
        func `removeSubscriptionRequest removes matching JID`() async {
            let service = makePresenceService()

            await service.handleEvent(.presenceSubscriptionRequest(from: contactJID), accountID: testAccountID)
            #expect(service.pendingSubscriptionRequests(accountID: testAccountID).count == 1)

            service.removeSubscriptionRequest(contactJID, accountID: testAccountID)
            #expect(service.pendingSubscriptionRequests(accountID: testAccountID).isEmpty)
        }

        @Test
        @MainActor
        func `removeSubscriptionRequest does nothing for unknown JID`() async throws {
            let service = makePresenceService()
            let otherJID = try #require(BareJID(localPart: "other", domainPart: "example.com"))

            await service.handleEvent(.presenceSubscriptionRequest(from: contactJID), accountID: testAccountID)
            #expect(service.pendingSubscriptionRequests(accountID: testAccountID).count == 1)

            service.removeSubscriptionRequest(otherJID, accountID: testAccountID)
            #expect(service.pendingSubscriptionRequests(accountID: testAccountID).count == 1)
        }
    }

    struct Disconnect {
        @Test
        @MainActor
        func `A requested disconnect clears contacts' presence and pending subscription requests`() async throws {
            let service = makePresenceService()

            // Set some presence and a pending subscription request
            let presence = makePresence(show: .away)
            let from = try JID.full(#require(FullJID(bareJID: contactJID, resourcePart: "res")))
            await service.handleEvent(.presenceUpdated(from: from, presence: presence), accountID: testAccountID)
            await service.handleEvent(.presenceSubscriptionRequest(from: contactJID), accountID: testAccountID)
            #expect(service.presence(for: contactJID, accountID: testAccountID) != nil)
            #expect(!service.pendingSubscriptionRequests(accountID: testAccountID).isEmpty)

            // A requested disconnect clears both
            await service.handleEvent(.disconnected(.requested), accountID: testAccountID)
            #expect(service.presence(for: contactJID, accountID: testAccountID) == nil)
            #expect(service.pendingSubscriptionRequests(accountID: testAccountID).isEmpty)
        }
    }

    struct MultiAccountIsolation {
        @Test
        @MainActor
        func `Disconnect clears only the disconnected account`() async throws {
            let service = makePresenceService()
            let account1 = UUID()
            let account2 = UUID()

            let from = try JID.full(#require(FullJID(bareJID: contactJID, resourcePart: "res")))
            let otherJID = try #require(BareJID(localPart: "other", domainPart: "example.com"))
            let otherFrom = try JID.full(#require(FullJID(bareJID: otherJID, resourcePart: "res")))

            // Account 1 gets presence + subscription
            await service.handleEvent(.presenceUpdated(from: from, presence: makePresence(show: .away)), accountID: account1)
            await service.handleEvent(.presenceSubscriptionRequest(from: contactJID), accountID: account1)

            // Account 2 gets presence + subscription
            await service.handleEvent(.presenceUpdated(from: otherFrom, presence: makePresence(show: .dnd)), accountID: account2)
            await service.handleEvent(.presenceSubscriptionRequest(from: otherJID), accountID: account2)

            #expect(service.presence(for: contactJID, accountID: account1) == .away)
            #expect(service.presence(for: otherJID, accountID: account2) == .dnd)
            #expect(service.pendingSubscriptionRequests(accountID: account1) == [contactJID])
            #expect(service.pendingSubscriptionRequests(accountID: account2) == [otherJID])
            #expect(service.pendingSubscriptionRequests(accountID: UUID()).isEmpty)

            // Disconnect account 1 — account 2's state remains
            await service.handleEvent(.disconnected(.requested), accountID: account1)
            #expect(service.presence(for: contactJID, accountID: account1) == nil)
            #expect(service.presence(for: otherJID, accountID: account2) == .dnd)
            #expect(service.pendingSubscriptionRequests(accountID: account1).isEmpty)
            #expect(service.pendingSubscriptionRequests(accountID: account2) == [otherJID])
        }
    }

    struct AccountScopedReads {
        @Test
        @MainActor
        func `presence(for:accountID:) resolves the requested account when the JID is on two`() async throws {
            let service = makePresenceService()
            let account1 = UUID()
            let account2 = UUID()
            let from = try JID.full(#require(FullJID(bareJID: contactJID, resourcePart: "res")))

            await service.handleEvent(.presenceUpdated(from: from, presence: makePresence(show: .away)), accountID: account1)
            await service.handleEvent(.presenceUpdated(from: from, presence: makePresence(show: .dnd)), accountID: account2)

            #expect(service.presence(for: contactJID, accountID: account1) == .away)
            #expect(service.presence(for: contactJID, accountID: account2) == .dnd)
        }

        @Test
        @MainActor
        func `presence(for:accountID:) returns nil for a JID on a different account`() async throws {
            let service = makePresenceService()
            let account1 = UUID()
            let account2 = UUID()
            let from = try JID.full(#require(FullJID(bareJID: contactJID, resourcePart: "res")))

            await service.handleEvent(.presenceUpdated(from: from, presence: makePresence(show: .away)), accountID: account1)

            #expect(service.presence(for: contactJID, accountID: account2) == nil)
        }

        @Test
        @MainActor
        func `statusMessage(for:accountID:) resolves the requested account and returns nil elsewhere`() async throws {
            let service = makePresenceService()
            let account1 = UUID()
            let account2 = UUID()
            let from = try JID.full(#require(FullJID(bareJID: contactJID, resourcePart: "res")))

            await service.handleEvent(.presenceUpdated(from: from, presence: makePresence(status: "On A")), accountID: account1)
            await service.handleEvent(.presenceUpdated(from: from, presence: makePresence(status: "On B")), accountID: account2)

            #expect(service.statusMessage(for: contactJID, accountID: account1) == "On A")
            #expect(service.statusMessage(for: contactJID, accountID: account2) == "On B")
            #expect(service.statusMessage(for: contactJID, accountID: UUID()) == nil)
        }
    }

    struct StatusDisplayName {
        @Test(
            arguments: [
                (PresenceService.PresenceStatus.available, "Available"),
                (PresenceService.PresenceStatus.away, "Away"),
                (PresenceService.PresenceStatus.xa, "Extended Away"),
                (PresenceService.PresenceStatus.dnd, "Do Not Disturb"),
                (PresenceService.PresenceStatus.offline, "Offline")
            ] as [(PresenceService.PresenceStatus, String)]
        )
        func `PresenceStatus displayName returns human-readable string`(status: PresenceService.PresenceStatus, expected: String) {
            #expect(status.displayName == expected)
        }
    }

    struct MyPresence {
        @Test
        @MainActor
        func `goOffline sets status to offline`() {
            let service = makePresenceService()
            #expect(service.myPresence == .available)

            service.goOffline(accountID: testAccountID)
            #expect(service.myPresence == .offline)
        }

        /// Locks in the optimistic-update contract: `applyPresence` must
        /// mutate `myPresence` and `myStatusMessage` BEFORE its first
        /// suspension point. SwiftUI views (and AX-driven consumers reading
        /// `kAXValueAttribute` on a `Picker.menu`) rely on this so the new
        /// state is visible without waiting for a network round-trip.
        @Test
        @MainActor
        func `applyPresence updates myPresence before awaiting connect`() async {
            let service = makePresenceService()
            service.goOffline(accountID: testAccountID)
            #expect(service.myPresence == .offline)

            let connectStarted = AsyncSemaphore()
            let releaseConnect = AsyncSemaphore()

            let task = Task { @MainActor in
                await service.applyPresence(
                    .available,
                    message: "back",
                    accountID: testAccountID,
                    connect: { _ in
                        await connectStarted.signal()
                        await releaseConnect.wait()
                    },
                    disconnect: { _ in }
                )
            }

            // Wait for connect to be entered — by then myPresence and
            // myStatusMessage must already reflect the new values.
            await connectStarted.wait()
            #expect(service.myPresence == .available)
            #expect(service.myStatusMessage == "back")

            await releaseConnect.signal()
            await task.value
        }
    }

    struct IdleBroadcast {
        @Test
        @MainActor
        func `broadcasts the held presence to every connected account, and nothing while offline`() async throws {
            let fixture = try await makeTwoConnectedAccounts()
            let presenceService = fixture.presenceService
            let aliceTransport = fixture.aliceTransport
            let bobTransport = fixture.bobTransport

            await aliceTransport.clearSentBytes()
            await bobTransport.clearSentBytes()

            // Auto-away: a held away status reaches both connected accounts.
            presenceService.myPresence = .away
            await presenceService.broadcastPresenceToAllAccounts()

            let awayAlice = await aliceTransport.sentBytes.map { String(decoding: $0, as: UTF8.self) }
            let awayBob = await bobTransport.sentBytes.map { String(decoding: $0, as: UTF8.self) }
            #expect(awayAlice.contains { $0.contains("<presence") && $0.contains("away") })
            #expect(awayBob.contains { $0.contains("<presence") && $0.contains("away") })

            // Offline: the broadcast emits no presence, so an offline user is never shown as away on the
            // still-connected accounts (the broadcast half of the offline guard; the activation half lives
            // in the un-injectable 30 s idle-monitor loop).
            await aliceTransport.clearSentBytes()
            await bobTransport.clearSentBytes()
            presenceService.myPresence = .offline
            await presenceService.broadcastPresenceToAllAccounts()

            let offlineAlice = await aliceTransport.sentBytes.map { String(decoding: $0, as: UTF8.self) }
            let offlineBob = await bobTransport.sentBytes.map { String(decoding: $0, as: UTF8.self) }
            #expect(offlineAlice.allSatisfy { !$0.contains("<presence") })
            #expect(offlineBob.allSatisfy { !$0.contains("<presence") })

            await fixture.teardown()
        }

        @Test
        @MainActor
        func `automatic Away tells contacts since when, but not on an account with a status of its own`() async throws {
            let fixture = try await makeTwoConnectedAccounts()
            let service = fixture.presenceService
            await service.applyAccountPresence(.dnd, message: nil, accountID: fixture.bobID, connect: { _ in }, disconnect: { _ in })
            await fixture.aliceTransport.clearSentBytes()
            await fixture.bobTransport.clearSentBytes()

            let idleSince = Date(timeIntervalSinceNow: -400)
            await service.applyIdleTransition(idleTime: 400, timeout: 300)
            let away = try await lastBroadcastPresence(on: fixture.aliceTransport)
            #expect(away.contains("<show>away</show>"))
            let since = try #require(away.firstMatch(of: /<idle xmlns="urn:xmpp:idle:1" since="([^"]+)"/)?.1)
            let sent = try #require(Date(xmppTimestamp: String(since)))
            #expect(abs(sent.timeIntervalSince(idleSince)) < 5)
            let overridden = try await lastBroadcastPresence(on: fixture.bobTransport)
            #expect(!overridden.contains("<idle"))

            await fixture.aliceTransport.clearSentBytes()
            await service.applyIdleTransition(idleTime: 0, timeout: 300)
            let back = try await lastBroadcastPresence(on: fixture.aliceTransport)
            #expect(!back.contains("<idle"))

            await fixture.teardown()
        }

        @Test
        @MainActor
        func `a status picked by the user is sent without an idle time`() async throws {
            let fixture = try await makeTwoConnectedAccounts()
            let service = fixture.presenceService
            await service.applyIdleTransition(idleTime: 400, timeout: 300)
            await fixture.aliceTransport.clearSentBytes()

            await service.setPresence(.away, message: nil, accountID: fixture.aliceID)

            let picked = try await lastBroadcastPresence(on: fixture.aliceTransport)
            #expect(picked.contains("away"))
            #expect(!picked.contains("<idle"))

            await fixture.teardown()
        }

        @Test
        @MainActor
        func `turning idle sharing off while automatically Away makes the user Available and ends the announcement`() async throws {
            let fixture = try await makeTwoConnectedAccounts()
            let service = fixture.presenceService
            let client = try #require(fixture.accountService.connectedClient(for: fixture.aliceID))
            let module = try #require(await client.module(ofType: PresenceModule.self))
            #expect(!service.sharesIdle)

            await service.setSharesIdle(true)
            #expect(module.features == [XMPPNamespaces.idle])
            await service.applyIdleTransition(idleTime: 400, timeout: 300)
            await fixture.aliceTransport.clearSentBytes()

            await service.setSharesIdle(false)

            #expect(service.myPresence == .available)
            #expect(module.features.isEmpty)
            let back = try await lastBroadcastPresence(on: fixture.aliceTransport)
            #expect(!back.contains("away"))
            #expect(!back.contains("<idle"))

            await fixture.teardown()
        }

        @Test
        @MainActor
        func `a new session announces it from the start, and one still signing in takes a change`() async throws {
            let services = try await makeTwoAccountServices()
            let presenceService = services.presenceService
            services.accountService.sharesIdle = { [weak presenceService] in presenceService?.sharesIdle ?? false }
            await presenceService.setSharesIdle(true)

            let connect = Task { try await services.accountService.connect(accountID: services.aliceID, password: "secret") }
            await services.aliceTransport.waitForSent(count: 1)
            let module = try #require(services.accountService.presenceModule(for: services.aliceID))
            #expect(services.accountService.connectedClient(for: services.aliceID) == nil)
            #expect(module.features == [XMPPNamespaces.idle])

            await presenceService.setSharesIdle(false)
            #expect(module.features.isEmpty)

            connect.cancel()
            await services.accountService.disconnect(accountID: services.aliceID)
        }

        @Test
        @MainActor
        func `turning idle sharing off keeps a status the user picked`() async {
            let service = makePresenceService()
            await service.setSharesIdle(true)
            service.myPresence = .away

            await service.applyIdleTransition(idleTime: 400, timeout: 300)

            await service.setSharesIdle(false)

            #expect(service.myPresence == .away)
            #expect(!service.isUserIdle)
        }
    }

    struct IdleTransitions {
        @Test
        @MainActor
        func `idle past timeout turns Available into Away until the return to activity`() async {
            let service = makePresenceService()
            #expect(service.myPresence == .available)
            await service.applyIdleTransition(idleTime: 400, timeout: 300)
            #expect(service.myPresence == .away)
            await service.applyIdleTransition(idleTime: 0, timeout: 300)
            #expect(service.myPresence == .available)
        }

        @Test
        @MainActor
        func `input on a locked screen does not end automatic Away`() async {
            let service = makePresenceService()
            await service.applyIdleTransition(idleTime: 400, timeout: 300)

            await service.applyIdleTransition(idleTime: 0, timeout: 300, isScreenLocked: true)
            #expect(service.isUserIdle)
            #expect(service.myPresence == .away)

            await service.applyIdleTransition(idleTime: 0, timeout: 300)
            #expect(!service.isUserIdle)
            #expect(service.myPresence == .available)
        }

        @Test(arguments: [PresenceService.PresenceStatus.away, .xa, .dnd])
        @MainActor
        func `contacts are told nothing when the user goes idle in a status of their own`(_ picked: PresenceService.PresenceStatus) async throws {
            let fixture = try await makeTwoConnectedAccounts()
            let service = fixture.presenceService
            await service.applyGlobalPresence(picked, message: nil, connect: { _ in }, disconnect: { _ in })
            await fixture.aliceTransport.clearSentBytes()

            await service.applyIdleTransition(idleTime: 400, timeout: 300)
            #expect(service.isUserIdle)
            await service.applyIdleTransition(idleTime: 0, timeout: 300)
            #expect(!service.isUserIdle)

            let sent = await fixture.aliceTransport.sentBytes.map { String(decoding: $0, as: UTF8.self) }
            #expect(sent.allSatisfy { !$0.contains("<presence") })
            await fixture.teardown()
        }

        @Test
        @MainActor
        func `going offline during auto-away cancels the pending restore`() async {
            let service = makePresenceService()
            await service.applyIdleTransition(idleTime: 400, timeout: 300)
            #expect(service.myPresence == .away)
            // The user deliberately goes Offline while still idle.
            service.goOffline(accountID: UUID())
            #expect(service.myPresence == .offline)
            // Returning to activity must not undo the deliberate Offline.
            await service.applyIdleTransition(idleTime: 0, timeout: 300)
            #expect(service.myPresence == .offline)
        }

        @Test
        @MainActor
        func `a manual status change during auto-away survives the idle return`() async {
            let service = makePresenceService()
            await service.applyIdleTransition(idleTime: 400, timeout: 300)
            #expect(service.myPresence == .away)
            // The user manually picks a non-offline status while still idle.
            await service.setPresence(.dnd, message: nil, accountID: testAccountID)
            #expect(service.myPresence == .dnd)
            // Returning to activity must not replace the manual choice with Available.
            await service.applyIdleTransition(idleTime: 0, timeout: 300)
            #expect(service.myPresence == .dnd)
        }

        @Test
        @MainActor
        func `a status change via the GUI applyPresence path during auto-away survives the idle return`() async {
            let service = makePresenceService()
            await service.applyIdleTransition(idleTime: 400, timeout: 300)
            #expect(service.myPresence == .away)
            // The user picks a non-offline status through the GUI path (StatusBarView/MenuBarStatusView → applyPresence).
            await service.applyPresence(.dnd, message: nil, accountID: testAccountID, connect: { _ in }, disconnect: { _ in })
            #expect(service.myPresence == .dnd)
            // Returning to activity must not replace the picked status with Available.
            await service.applyIdleTransition(idleTime: 0, timeout: 300)
            #expect(service.myPresence == .dnd)
        }
    }

    @MainActor
    struct AutoAwayApplication {
        @Test
        func `automatic Away applies to an account without its own status until the user returns`() async {
            let service = makePresenceService()
            #expect(!service.isAutoAwayApplied(to: testAccountID))

            await service.applyIdleTransition(idleTime: 400, timeout: 300)
            #expect(service.isAutoAwayApplied(to: testAccountID))

            await service.applyIdleTransition(idleTime: 0, timeout: 300)
            #expect(!service.isAutoAwayApplied(to: testAccountID))
        }

        @Test
        func `automatic Away leaves an account with its own status alone`() async {
            let service = makePresenceService()
            await service.applyAccountPresence(.away, message: nil, accountID: testAccountID, connect: { _ in }, disconnect: { _ in })

            await service.applyIdleTransition(idleTime: 400, timeout: 300)

            #expect(!service.isAutoAwayApplied(to: testAccountID))
        }

        @Test(arguments: [PresenceService.PresenceStatus.away, .xa, .dnd, .offline])
        func `a status picked before going idle stays the user's own`(_ picked: PresenceService.PresenceStatus) async {
            let service = makePresenceService()
            await service.applyGlobalPresence(picked, message: nil, connect: { _ in }, disconnect: { _ in })

            await service.applyIdleTransition(idleTime: 400, timeout: 300)

            #expect(service.myPresence == picked)
            #expect(!service.isAutoAwayApplied(to: testAccountID))
        }

        @Test
        func `picking a status while idle ends automatic Away`() async {
            let service = makePresenceService()
            await service.applyIdleTransition(idleTime: 400, timeout: 300)

            await service.applyGlobalPresence(.away, message: nil, connect: { _ in }, disconnect: { _ in })

            #expect(!service.isAutoAwayApplied(to: testAccountID))
            #expect(!service.isUserIdle)
        }
    }

    struct ConnectionStateClassification {
        @Test(arguments: [
            (AccountService.ConnectionState?.none, true),
            (.some(.disconnected), true),
            (.some(.error("oops")), true),
            (.some(.connecting), false),
            (.some(.connected(FullJID(bareJID: contactJID, resourcePart: "res")!)), false)
        ] as [(AccountService.ConnectionState?, Bool)])
        func `isDisconnected classifies every ConnectionState case`(
            state: AccountService.ConnectionState?,
            expected: Bool
        ) {
            #expect(PresenceService.isDisconnected(state: state) == expected)
        }

        @Test(arguments: [
            (AccountService.ConnectionState?.none, false),
            (.some(.disconnected), false),
            (.some(.error("oops")), true),
            (.some(.connecting), true),
            (.some(.connected(FullJID(bareJID: contactJID, resourcePart: "res")!)), true)
        ] as [(AccountService.ConnectionState?, Bool)])
        func `needsTeardown classifies every ConnectionState case`(
            state: AccountService.ConnectionState?,
            expected: Bool
        ) {
            #expect(PresenceService.needsTeardown(state: state) == expected)
        }
    }
}
