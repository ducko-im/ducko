import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

struct ShareStatusCase: Sendable, CustomTestStringConvertible {
    let item: String
    let hasRequest: Bool
    let preApproval: Bool
    /// Nil when sharing throws `preApprovalUnavailable`.
    let expected: ShareStatusResult?
    let sentCount: Int

    var testDescription: String {
        "\(item), request: \(hasRequest), pre-approval: \(preApproval)"
    }
}

struct ShareStatusDecisionCase: Sendable, CustomTestStringConvertible {
    let subscription: Contact.Subscription?
    let isPreApproved: Bool
    let hasRequest: Bool
    let supportsPreApproval: Bool?

    var testDescription: String {
        "subscription: \(subscription?.rawValue ?? "not in roster"), pre-approved: \(isPreApproved), request: \(hasRequest), support: \(supportsPreApproval.map(String.init) ?? "unknown")"
    }

    static let all: [ShareStatusDecisionCase] = {
        let subscriptions: [Contact.Subscription?] = [nil, Contact.Subscription.none, .to, .from, .both]
        return subscriptions.flatMap { subscription in
            (subscription == nil ? [false] : [false, true]).flatMap { isPreApproved in
                [false, true].flatMap { hasRequest in
                    [nil, false, true].map { support in
                        ShareStatusDecisionCase(subscription: subscription, isPreApproved: isPreApproved, hasRequest: hasRequest, supportsPreApproval: support)
                    }
                }
            }
        }
    }()
}

extension RosterServiceTests {
    @MainActor
    struct ShareStatus {
        private static let bob = BareJID(localPart: "bob", domainPart: "example.com")!

        nonisolated static let cases: [ShareStatusCase] = [
            ShareStatusCase(item: "<item jid='bob@example.com' subscription='to'/>", hasRequest: true, preApproval: false, expected: .approved, sentCount: 1),
            ShareStatusCase(item: "<item jid='bob@example.com' subscription='to'/>", hasRequest: false, preApproval: true, expected: .preApprovalSent, sentCount: 1),
            ShareStatusCase(item: "<item jid='bob@example.com' subscription='to'/>", hasRequest: false, preApproval: false, expected: nil, sentCount: 0),
            ShareStatusCase(item: "<item jid='bob@example.com' subscription='both'/>", hasRequest: true, preApproval: true, expected: .alreadyShared, sentCount: 0),
            ShareStatusCase(item: "<item jid='bob@example.com' subscription='to' approved='true'/>", hasRequest: false, preApproval: true, expected: .alreadyPreApproved, sentCount: 0),
            ShareStatusCase(item: "<item jid='bob@example.com' subscription='to' approved='true'/>", hasRequest: true, preApproval: true, expected: .approved, sentCount: 1)
        ]

        @Test(arguments: cases)
        func `sharing status approves, pre-approves or sends nothing`(_ testCase: ShareStatusCase) async throws {
            let fixture = RosterCommandFixture()
            let presence = makePresenceService()
            fixture.roster.setPresenceService(presence)
            try await fixture.connect(items: testCase.item, preApproval: testCase.preApproval)
            if testCase.hasRequest {
                await presence.handleEvent(.presenceSubscriptionRequest(from: Self.bob), accountID: fixture.accountID)
            }

            let result: ShareStatusResult?
            do {
                result = try await fixture.roster.shareStatus(jidString: "bob@example.com", accountID: fixture.accountID)
            } catch RosterService.RosterServiceError.preApprovalUnavailable {
                result = nil
            }

            #expect(result == testCase.expected)
            let sent = await fixture.transport.sentBytes.map { String(decoding: $0, as: UTF8.self) }
            #expect(sent.count(where: { $0.contains("type=\"subscribed\"") }) == testCase.sentCount)
            if result == .approved {
                #expect(presence.pendingSubscriptionRequests(accountID: fixture.accountID).isEmpty)
            }
            await fixture.close()
        }

        @Test(arguments: ShareStatusDecisionCase.all)
        func `the decision follows the order offline, shared, request, pre-approved, support`(_ testCase: ShareStatusDecisionCase) {
            let contact = testCase.subscription.map {
                Contact(id: UUID(), accountID: UUID(), jid: Self.bob, subscription: $0, isPreApproved: testCase.isPreApproved, groups: [], isBlocked: false, createdAt: Date())
            }
            let expected: ShareStatusDecision = if testCase.supportsPreApproval == nil {
                .unknown
            } else if testCase.subscription == .from || testCase.subscription == .both {
                .alreadyShared
            } else if testCase.hasRequest {
                .approveRequest
            } else if testCase.isPreApproved {
                .alreadyPreApproved
            } else if testCase.supportsPreApproval == true {
                .preApprove
            } else {
                .unavailable
            }

            let decision = ShareStatusDecision(contact: contact, hasInboundRequest: testCase.hasRequest, supportsPreApproval: testCase.supportsPreApproval)

            #expect(decision == expected)
        }

        @Test(arguments: [("to", "both", true), ("none", "from", true), ("none", "to", false)])
        func `a push that shares status drops the contact's request`(before: String, after: String, drops: Bool) async throws {
            let fixture = RosterCommandFixture()
            let presence = makePresenceService()
            fixture.roster.setPresenceService(presence)
            try await fixture.connect(items: "<item jid='bob@example.com' subscription='\(before)'/>")
            await presence.handleEvent(.presenceSubscriptionRequest(from: Self.bob), accountID: fixture.accountID)

            await fixture.transport.simulateReceive("<iq type='set' id='shared'><query xmlns='jabber:iq:roster' ver='shared'><item jid='bob@example.com' subscription='\(after)'/></query></iq>")
            try await fixture.waitForApplication(version: "shared")

            #expect(presence.pendingSubscriptionRequests(accountID: fixture.accountID).isEmpty == drops)
            await fixture.close()
        }
    }
}
