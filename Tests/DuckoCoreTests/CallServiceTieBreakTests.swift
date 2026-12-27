import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

/// Two people call each other at the same moment. The lower id wins.
@MainActor
struct CallServiceTieBreakTests {
    @Test
    func `the winner refuses the other call and waits for its own answer`() async throws {
        let device = try CallDevice("alice@example.com/mac", callID: { _ in "a" })
        try await device.call()

        await device.hear(.propose([.audio]), "b")
        #expect(device.sent == ["propose", "reject expired tie-break"])
        #expect(device.sentStanzas.last?.attribute("to") == "bob@example.com/phone")
        #expect(device.phase == .proposing)

        await device.hear(.retract(CallEndReason(.expired), isTieBreak: true), "b")
        await device.hear(.proceed, "a")
        #expect(device.phase == .connecting)
        #expect(device.rows.values.map(\.callIDs) == [["a", "b"]])
    }

    @Test
    func `a call remembers and refuses eight losing proposals, and drops any further one`() async throws {
        let device = try CallDevice("alice@example.com/mac", callID: { _ in "a" })
        try await device.call()

        for index in 1 ... 12 {
            await device.hear(.propose([.audio]), "b\(index)")
            await device.hear(.retract(CallEndReason(.expired), isTieBreak: true), "b\(index)")
        }

        #expect(device.sent.count { $0 == "reject expired tie-break" } == 8)
        #expect(device.current?.lostCallIDs == (1 ... 8).map { "b\($0)" })
        #expect(device.changes.count { $0 == .merged } == 8)
        try await CallStep.hangUp.run(device)
        #expect(hasEnded("b8", on: device))
        #expect(!hasEnded("b9", on: device))
    }

    /// The stream can repeat what the archive has.
    @Test(arguments: [(archived: 12, streamed: 0), (archived: 4, streamed: 12)])
    func `a call in the archive remembers eight losing proposals`(archived: Int, streamed: Int) async throws {
        let device = try CallDevice("alice@example.com/mac")
        try await device.beginSession(as: "new")
        let phone = "alice@example.com/phone"
        for index in 0 ..< streamed {
            await device.hear(.propose([.audio]), "b\(index + 1)", delayedBy: .seconds(300))
            await device.overhear(.reject(CallEndReason(.expired), isTieBreak: true), "b\(index + 1)", to: "bob@example.com/phone")
        }

        await device.finishCatchUp(with: [device.archived(.propose([.audio]), "a", from: phone, to: "bob@example.com", age: .seconds(300))]
            + (1 ... archived).flatMap { index in
                [
                    device.archived(.propose([.audio]), "b\(index)", from: "bob@example.com/phone", to: "alice@example.com", age: .seconds(300)),
                    device.archived(.reject(CallEndReason(.expired), isTieBreak: true), "b\(index)", from: phone, to: "bob@example.com/phone", age: .seconds(299))
                ]
            })

        #expect(device.rows.values.map(\.callIDs) == [Set(["a"] + (1 ... 8).map { "b\($0)" })])
        #expect(!hasEnded("b9", on: device))
    }

    private func hasEnded(_ callID: String, on device: CallDevice) -> Bool {
        guard let bob = BareJID.parse("bob@example.com") else { return false }
        return device.service.hasEnded(CallService.CallKey(accountID: device.accountID, peer: bob, callID: callID))
    }

    @Test
    func `a call that ended here before it lost in the archive keeps a record of its own`() async throws {
        let device = try CallDevice("alice@example.com/mac")
        await device.hear(.propose([.audio]), "b")
        try await CallStep.hangUp.run(device)
        await device.pass(.seconds(10))
        try await device.beginSession(as: "new")
        let (bob, phone) = ("bob@example.com/phone", "alice@example.com/phone")

        await device.finishCatchUp(with: [
            device.archived(.propose([.audio]), "b", from: bob, to: "alice@example.com", age: .seconds(10)),
            device.archived(.propose([.audio]), "a", from: phone, to: "bob@example.com", age: .seconds(5)),
            device.archived(.retract(CallEndReason(.expired), isTieBreak: true), "b", from: bob, to: "alice@example.com", age: .seconds(4)),
            device.archived(.proceed, "a", from: bob, to: phone, age: .seconds(4))
        ])

        #expect(device.row("b")?.callIDs == ["b"])
        #expect(device.outcome("b") == .declined)
        #expect(device.row("a")?.callIDs == ["a"])
    }

    @Test
    func `the loser takes back its own call and answers the other without ringing`() async throws {
        let device = try CallDevice("alice@example.com/mac", callID: { _ in "b" })
        try await device.call()
        let row = device.current?.id

        await device.hear(.propose([.audio]), "a")
        await device.hear(.reject(CallEndReason(.expired), isTieBreak: true), "b")

        #expect(device.sent == ["propose", "retract expired tie-break", "proceed"])
        #expect(device.current?.id == row)
        #expect(device.current?.callID == "a")
        #expect(device.current?.direction == .incoming)
        // It goes on with the audio it prepared.
        #expect(device.engine.sessions.count == 1)

        try await device.hearJingle("session-initiate", "a", CallXML.bundle + CallXML.audio())
        #expect(device.sent.suffix(2) == ["result", "session-accept"])
        #expect(device.rows.count == 1)
    }

    @Test
    func `both sides that pick one id go by their addresses`() async throws {
        let lower = try CallDevice("alice@example.com/mac", callID: { _ in "same" })
        let higher = try CallDevice("bob@example.com/mac", contacts: ["alice@example.com"], callID: { _ in "same" })
        try await lower.call()
        try await higher.call("alice@example.com")

        await lower.hear(.propose([.audio]), "same", from: "bob@example.com/mac")
        await higher.hear(.propose([.audio]), "same", from: "alice@example.com/mac")

        #expect(lower.sent == ["propose"])
        #expect(lower.phase == .proposing)
        #expect(higher.sent == ["propose", "proceed"])
        #expect(higher.phase == .connecting)
    }

    @Test
    func `a device that only watches says nothing and does not ring for the loser`() async throws {
        let device = try CallDevice("alice@example.com/mac")
        await device.overhear(.propose([.audio]), "a")

        await device.hear(.propose([.audio]), "b")

        #expect(device.sent.isEmpty)
        #expect(device.service.calls.map(\.phase) == [.placedElsewhere])
        #expect(device.rows.values.map(\.callIDs) == [["a", "b"]])
    }

    /// The phone placed its call and answers the winner by itself.
    @Test
    func `a watching device stops ringing once the phone's own call wins, and never answers for it`() async throws {
        let device = try CallDevice("alice@example.com/mac")
        await device.hear(.propose([.audio]), "b")
        #expect(device.phase == .ringingHere)

        await device.overhear(.propose([.audio]), "a")

        #expect(device.sent == ["ringing"])
        #expect(device.current == nil)
        #expect(device.hasClosedItsMedia)
        #expect(device.rows.values.map(\.direction) == [.outgoing])
    }

    @Test
    func `a watching device rings for a winner until the phone answers it`() async throws {
        let device = try CallDevice("alice@example.com/mac")
        await device.overhear(.propose([.audio]), "b")

        await device.hear(.propose([.audio]), "a")
        #expect(device.phase == .ringingHere)
        #expect(device.sent == ["ringing"])

        await device.overhear(.retract(CallEndReason(.expired), isTieBreak: true), "b")
        await device.overhear(.proceed, "a", to: "bob@example.com/phone")
        #expect(device.outcome("a") == .answeredElsewhere)
        #expect(device.rows.count == 1)
    }

    @Test
    func `a tie-break ends a call that is still open on a watching device`() async throws {
        let device = try CallDevice("alice@example.com/mac")
        await device.hear(.propose([.audio]), "b")

        await device.hear(.retract(CallEndReason(.expired), isTieBreak: true), "b")

        #expect(device.outcome("b") == .cancelled)
    }

    @Test
    func `an undecided call does not take part`() async throws {
        let device = try CallDevice("alice@example.com/mac", callID: { _ in "b" })
        await device.hear(.propose([.audio]), "a")
        await device.pass(.seconds(60))
        device.clearSent()

        try await device.call()

        #expect(device.sent == ["propose"])
    }

    @Test
    func `a call on another account counts as busy`() async throws {
        let device = try CallDevice("alice@example.com/mac", callID: { _ in "b" })
        try await device.call()
        let message = CallMessage(id: "a", action: .propose([.audio])).message(to: .full(device.jid), stanzaID: "1")
        var element = message.element
        element.setAttribute("from", value: "bob@example.com/phone")

        device.service.receiveCallEvent(.messageReceived(XMPPMessage(element: element)), accountID: UUID())
        await device.settle()

        #expect(device.current?.callID == "b")
        #expect(device.outcome("a") == .missedWhileOnCall)
    }
}
