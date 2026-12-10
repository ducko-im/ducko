import DuckoCore
import DuckoXMPP
import Foundation
import Testing
@testable import DuckoUI

struct StatusSharingCase: Sendable, CustomTestStringConvertible {
    let subscription: Contact.Subscription
    let isOutboundPending: Bool
    let hasInboundRequest: Bool
    let isPreApproved: Bool
    let supportsPreApproval: Bool?

    var testDescription: String {
        "\(subscription), outbound \(isOutboundPending), inbound \(hasInboundRequest), pre-approved \(isPreApproved), support \(supportsPreApproval.map(String.init) ?? "unknown")"
    }

    nonisolated static let all: [StatusSharingCase] = [Contact.Subscription.none, .to, .from, .both].flatMap { subscription in
        [false, true].flatMap { isOutboundPending in
            [false, true].flatMap { hasInboundRequest in
                [false, true].flatMap { isPreApproved in
                    [nil, false, true].map { supportsPreApproval in
                        StatusSharingCase(
                            subscription: subscription, isOutboundPending: isOutboundPending, hasInboundRequest: hasInboundRequest,
                            isPreApproved: isPreApproved, supportsPreApproval: supportsPreApproval
                        )
                    }
                }
            }
        }
    }
}

struct StatusSharingTests {
    private static func contact(
        subscription: Contact.Subscription, isOutboundPending: Bool = false, isPreApproved: Bool = false
    ) throws -> Contact {
        try Contact(
            id: UUID(), accountID: UUID(), jid: #require(BareJID.parse("lena@pond.example")), name: "Lena", subscription: subscription,
            ask: isOutboundPending ? "subscribe" : nil, isPreApproved: isPreApproved, groups: [], isBlocked: false, createdAt: Date()
        )
    }

    @Test(arguments: [
        (Contact.Subscription.both, "Shared both ways"),
        (.to, "Only you see theirs"),
        (.from, "Only Lena sees yours"),
        (.none, "Not shared")
    ])
    func `the status says who sees whose status`(subscription: Contact.Subscription, label: String) throws {
        let sharing = try StatusSharing(contact: Self.contact(subscription: subscription), hasInboundRequest: false, supportsPreApproval: true)

        #expect(sharing.label == label)
    }

    @Test(arguments: [Contact.Subscription.from, .both])
    func `a pre-approval the server kept after the contact subscribed adds no line`(subscription: Contact.Subscription) throws {
        let contact = try Self.contact(subscription: subscription, isPreApproved: true)

        let sharing = StatusSharing(contact: contact, hasInboundRequest: false, supportsPreApproval: true)

        #expect(sharing.lines.isEmpty)
    }

    @Test(arguments: StatusSharingCase.all)
    func `the lines and actions follow the subscription, the requests and the server`(_ testCase: StatusSharingCase) throws {
        let contact = try Self.contact(subscription: testCase.subscription, isOutboundPending: testCase.isOutboundPending, isPreApproved: testCase.isPreApproved)

        let sharing = StatusSharing(contact: contact, hasInboundRequest: testCase.hasInboundRequest, supportsPreApproval: testCase.supportsPreApproval)

        let receivesNoStatusFromThem = testCase.subscription == .none || testCase.subscription == .from
        let sharesNoStatusWithThem = testCase.subscription == .none || testCase.subscription == .to
        var expectedLines: [String] = []
        if testCase.isOutboundPending { expectedLines.append("Waiting for Lena to answer.") }
        if sharesNoStatusWithThem, testCase.isPreApproved { expectedLines.append("Lena can see your status as soon as Lena asks.") }
        if sharesNoStatusWithThem, testCase.supportsPreApproval == false, !testCase.hasInboundRequest, !testCase.isPreApproved {
            expectedLines.append("If Lena asks to see it, you can accept.")
        }
        let offersShareStatus = testCase.supportsPreApproval != nil && sharesNoStatusWithThem
            && (testCase.hasInboundRequest || (!testCase.isPreApproved && testCase.supportsPreApproval == true))
        #expect(sharing.lines == expectedLines)
        #expect(sharing.offersShareStatus == offersShareStatus)
        #expect(sharing.offersAskToSee == (receivesNoStatusFromThem && !testCase.isOutboundPending))
    }
}
