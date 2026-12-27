import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

/// A way to do something to a device, told by its name in a test's output.
struct CallStep: CustomTestStringConvertible {
    let testDescription: String
    let run: @MainActor @Sendable (CallDevice) async throws -> Void

    init(_ name: String, _ run: @escaping @MainActor @Sendable (CallDevice) async throws -> Void) {
        self.testDescription = name
        self.run = run
    }

    static let ring = CallStep("ringing") { await $0.hear(.propose([.audio]), "in") }
    static let quiet = CallStep("quiet") {
        $0.accounts.isDoNotDisturb = true
        await $0.hear(.propose([.audio]), "in")
    }

    static let placedElsewhere = CallStep("placed on the phone") { await $0.overhear(.propose([.audio]), "in") }
    static let undecided = CallStep("undecided") {
        try await ring.run($0)
        await $0.pass(.seconds(60))
    }

    static let place = CallStep("placed here") { try await $0.call() }
    static let placeAndWait = CallStep("placed here 30 seconds ago") {
        try await $0.call()
        await $0.pass(.seconds(30))
    }

    static let answeredThere = CallStep("answered by the peer, without a session") {
        try await $0.call()
        // The engine's offer never comes.
        _ = $0.media?.holdNextCall()
        await $0.hear(.proceed, "own-1")
    }

    static let answerHere = CallStep("answered here, without a session") {
        try await ring.run($0)
        try await $0.acceptCurrent()
    }

    static let answerTwice = CallStep("answered here and on the phone, without a session") {
        try await answerHere.run($0)
        await $0.overhear(.proceed, "in", to: "bob@example.com/phone")
    }

    static let run = CallStep("running") {
        try await ring.run($0)
        try await $0.connectCall("in")
    }

    static let hangUp = CallStep("the user hangs up") {
        try $0.service.hangUp(#require($0.service.calls.last?.id))
        await $0.settle()
    }

    static let goOffline = CallStep("the user goes offline") {
        $0.service.purgeAccount($0.accountID)
        await $0.settle()
    }

    static let mute = CallStep("the chat is muted") { $0.accounts.muted = $0.accounts.contacts }
    static let doNotDisturb = CallStep("the account is on Do Not Disturb") { $0.accounts.isDoNotDisturb = true }
    static let removeContacts = CallStep("the caller is not in the contact list, or was removed elsewhere") { $0.accounts.contacts = [] }

    static func wait(_ seconds: Int) -> CallStep {
        CallStep("\(seconds) seconds pass") { await $0.pass(.seconds(seconds)) }
    }

    static func hear(_ action: CallMessage.Action, _ callID: String = "in", from sender: String = "bob@example.com/phone") -> CallStep {
        CallStep("\(sender) sends \(action)") { await $0.hear(action, callID, from: sender) }
    }
}

enum CallServiceTests {
    @MainActor
    struct Ringing {
        @Test
        func `a contact's call rings, and only the caller's device is told`() async throws {
            let device = try CallDevice("alice@example.com/mac")

            await device.hear(.propose([.audio]), "in")

            #expect(device.phase == .ringingHere)
            #expect(device.sent == ["ringing"])
            #expect(device.sentStanzas.first?.attribute("to") == "bob@example.com/phone")
            #expect(device.engine.microphoneRequests == 0)
        }

        @Test(arguments: [CallStep.mute, .doNotDisturb, .removeContacts])
        func `a call that must not ring stays quiet, tells the caller nothing, and is missed`(reason: CallStep) async throws {
            let device = try CallDevice("alice@example.com/mac")
            try await reason.run(device)

            await device.hear(.propose([.audio]), "in")

            #expect(device.current == nil)
            #expect(device.service.calls.map(\.phase) == [.quiet])
            await device.pass(.seconds(60))
            await device.pass(.seconds(5))
            #expect(device.row("in")?.hasRung == false)
            #expect(device.outcome("in") == .missed)
            #expect(device.sent.isEmpty)
        }

        @Test
        func `a host without an engine lists a call, stays silent, and can decline it`() async throws {
            let device = try CallDevice("alice@example.com/cli", hasEngine: false)

            await device.hear(.propose([.audio]), "in")
            #expect(device.service.calls.map(\.phase) == [.quiet])
            #expect(device.sent.isEmpty)

            try device.service.decline(#require(device.service.calls.first?.id))
            await device.settle()
            #expect(device.sent == ["reject decline"])
            #expect(device.outcome("in") == .declined)
        }

        @Test(arguments: [CallStep.ring, .place, .run])
        func `a second caller who would have rung gets busy`(first: CallStep) async throws {
            let device = try CallDevice("alice@example.com/mac", contacts: ["bob@example.com", "carol@example.com"])
            try await first.run(device)
            let current = device.current?.callID
            device.clearSent()

            await device.hear(.propose([.audio]), "second", from: "carol@example.com/phone")

            #expect(device.sent == ["reject busy"])
            #expect(device.outcome("second") == .missedWhileOnCall)
            #expect(device.current?.callID == current)
        }

        @Test
        func `a second caller who would not have rung learns nothing`() async throws {
            let device = try CallDevice("alice@example.com/mac")
            try await CallStep.run.run(device)

            await device.hear(.propose([.audio]), "second", from: "mallory@example.com/phone")

            #expect(device.sent.isEmpty)
            #expect(device.service.calls.map(\.phase) == [.live, .quiet])
        }

        @Test
        func `a call that is taken elsewhere while the contact list settles does not ring`() async throws {
            let device = try CallDevice("alice@example.com/mac")
            let hold = AsyncSemaphore()
            device.accounts.contactsHold = hold
            await device.hear(.propose([.audio]), "in")
            await device.overhear(.proceed, "in")

            await hold.signal()
            await device.settle()

            #expect(device.sent.isEmpty)
            #expect(device.outcome("in") == .answeredElsewhere)
        }

        @Test
        func `a message from a room, or from the user, is no call`() async throws {
            let device = try CallDevice("alice@example.com/mac", contacts: ["room@muc.example.com", "alice@example.com"])
            try device.accounts.rooms = [#require(BareJID.parse("room@muc.example.com"))]

            await device.hear(.propose([.audio]), "in", from: "room@muc.example.com/bob")
            await device.hear(.propose([.audio]), "own", from: "alice@example.com/phone")
            await device.finishCatchUp(with: [
                device.archived(.propose([.audio]), "old", from: "room@muc.example.com/bob", to: "alice@example.com", age: .seconds(5))
            ])

            #expect(device.rows.isEmpty)
        }
    }

    // MARK: - Endings

    struct Ending: CustomTestStringConvertible {
        let state: CallStep
        let end: CallStep
        let sent: [String]
        let outcome: CallOutcome?
        var problem: CallProblem?

        var testDescription: String {
            "\(state.testDescription): \(end.testDescription)"
        }
    }

    @MainActor
    struct Endings {
        @Test(arguments: [
            Ending(state: .place, end: .hangUp, sent: ["retract cancel"], outcome: .cancelled),
            Ending(state: .place, end: .wait(60), sent: ["retract cancel"], outcome: .noAnswer),
            Ending(state: .ring, end: .hangUp, sent: ["reject decline"], outcome: .declined),
            Ending(state: .answeredThere, end: .hangUp, sent: ["retract cancel", "finish success"], outcome: .cancelled),
            Ending(
                state: .answeredThere, end: .wait(30), sent: ["retract connectivity-error", "finish connectivity-error"],
                outcome: .failed, problem: .connectionLost
            ),
            Ending(state: .answerHere, end: .hangUp, sent: ["reject decline", "finish success"], outcome: .cancelled),
            Ending(
                state: .answerHere, end: .wait(30), sent: ["reject connectivity-error", "finish connectivity-error"],
                outcome: .failed, problem: .connectionLost
            ),
            Ending(state: .answerTwice, end: .hangUp, sent: [], outcome: .answeredElsewhere),
            Ending(state: .answerTwice, end: .wait(30), sent: [], outcome: .answeredElsewhere),
            Ending(state: .run, end: .hangUp, sent: ["session-terminate success", "finish success"], outcome: .answered)
        ] as [Ending])
        func `an ending by the user or a limit tells the peer what it needs`(ending: Ending) async throws {
            try await expect(ending)
        }

        @Test(arguments: [
            Ending(state: .ring, end: .hear(.retract(CallEndReason(.cancel))), sent: [], outcome: .missed),
            Ending(state: .quiet, end: .hear(.retract(CallEndReason(.cancel))), sent: [], outcome: .missed),
            Ending(state: .undecided, end: .hear(.retract(CallEndReason(.cancel))), sent: [], outcome: .missed),
            Ending(state: .undecided, end: .wait(5), sent: [], outcome: .missed),
            Ending(state: .place, end: .hear(.reject(nil), "own-1"), sent: [], outcome: .declined),
            Ending(state: .place, end: .hear(.reject(CallEndReason(.decline)), "own-1"), sent: [], outcome: .declined),
            Ending(state: .place, end: .hear(.reject(CallEndReason(.busy)), "own-1"), sent: [], outcome: .busy),
            Ending(state: .place, end: .hear(.reject(CallEndReason(.expired)), "own-1"), sent: [], outcome: .noAnswer),
            Ending(state: .placeAndWait, end: .hear(.reject(nil), "own-1"), sent: [], outcome: .noAnswer),
            Ending(state: .placeAndWait, end: .hear(.reject(CallEndReason(.decline)), "own-1"), sent: [], outcome: .declined),
            Ending(state: .answerHere, end: .hear(.retract(CallEndReason(.cancel))), sent: [], outcome: .failed),
            Ending(state: .run, end: CallStep("the peer hangs up") {
                try await $0.hearJingle("session-terminate", "in", CallEndReason(.success).xml)
            }, sent: ["result", "finish success"], outcome: .answered),
            Ending(state: .run, end: .hear(.finish(CallEndReason(.success))), sent: ["finish success"], outcome: .answered),
            // The peer began a new session meanwhile, under another resource.
            Ending(state: .run, end: .hear(.finish(CallEndReason(.success)), from: "bob@example.com/new"), sent: ["finish success"], outcome: .answered)
        ] as [Ending])
        func `an ending by the peer needs no more than a finish`(ending: Ending) async throws {
            try await expect(ending)
        }

        @Test(arguments: [
            (CallMessage.Action.proceed, CallOutcome.answeredElsewhere),
            (.reject(CallEndReason(.decline)), .declinedElsewhere),
            (.reject(nil), .declinedElsewhere),
            (.reject(CallEndReason(.busy)), .missed)
        ], [CallStep.ring, .quiet, .undecided])
        func `the phone ends a call here without a word from this device`(phone: (action: CallMessage.Action, outcome: CallOutcome), state: CallStep) async throws {
            let device = try CallDevice("alice@example.com/mac")
            try await state.run(device)
            device.clearSent()

            await device.overhear(phone.action, "in")

            #expect(device.outcome("in") == phone.outcome)
            #expect(device.sent.isEmpty)
            #expect(device.service.calls.isEmpty)
        }

        @Test(arguments: [
            Ending(state: .placedElsewhere, end: .hear(.proceed), sent: [], outcome: .answeredElsewhere),
            Ending(state: .placedElsewhere, end: .hear(.reject(CallEndReason(.busy))), sent: [], outcome: .busy),
            Ending(state: .placedElsewhere, end: CallStep("the phone cancels") {
                await $0.overhear(.retract(CallEndReason(.cancel)), "in")
            }, sent: [], outcome: .cancelled),
            Ending(state: .placedElsewhere, end: CallStep("the phone gives up after a minute") {
                await $0.pass(.seconds(61))
                await $0.overhear(.retract(CallEndReason(.cancel)), "in")
            }, sent: [], outcome: .noAnswer),
            Ending(state: .placedElsewhere, end: CallStep("nobody says anything") {
                await $0.pass(.seconds(60))
                await $0.pass(.seconds(5))
            }, sent: [], outcome: .noAnswer)
        ] as [Ending])
        func `a call placed on the phone ends as it does there`(ending: Ending) async throws {
            try await expect(ending)
        }

        @Test(arguments: [
            Ending(state: .ring, end: .goOffline, sent: [], outcome: nil),
            Ending(state: .quiet, end: .goOffline, sent: [], outcome: nil),
            Ending(state: .undecided, end: .goOffline, sent: [], outcome: nil),
            Ending(state: .placedElsewhere, end: .goOffline, sent: [], outcome: nil),
            Ending(state: .place, end: .goOffline, sent: ["retract cancel"], outcome: .cancelled),
            Ending(state: .answerHere, end: .goOffline, sent: ["reject decline", "finish success"], outcome: .cancelled),
            Ending(state: .run, end: .goOffline, sent: ["session-terminate success", "finish success"], outcome: .answered)
        ] as [Ending])
        func `going offline ends a call of this device and leaves any other to the phone`(ending: Ending) async throws {
            try await expect(ending)
        }

        private func expect(_ ending: Ending, sourceLocation: SourceLocation = #_sourceLocation) async throws {
            let device = try CallDevice("alice@example.com/mac")
            try await ending.state.run(device)
            device.clearSent()

            try await ending.end.run(device)

            #expect(device.sent == ending.sent, sourceLocation: sourceLocation)
            #expect(device.rows.values.first?.ending?.outcome == ending.outcome, sourceLocation: sourceLocation)
            #expect(device.rows.values.first?.ending?.problem == ending.problem, sourceLocation: sourceLocation)
            #expect(device.service.calls.isEmpty, sourceLocation: sourceLocation)
            #expect(device.hasClosedItsMedia, sourceLocation: sourceLocation)
        }

        @Test
        func `media without encryption is refused, and only the peer learns why`() async throws {
            let device = try CallDevice("alice@example.com/mac")
            try await CallStep.answerHere.run(device)
            device.clearSent()

            try await device.hearJingle("session-initiate", "in", CallXML.audio().replacing(/<fingerprint.*<\/fingerprint>/, with: ""))

            #expect(device.sent == ["result", "session-terminate security-error", "finish connectivity-error"])
            #expect(device.row("in")?.ending == CallEnding(outcome: .failed, problem: .notEncrypted, length: nil))
        }

        @Test
        func `media the engine cannot use ends the call with the reason`() async throws {
            let device = try CallDevice("alice@example.com/mac")
            try await CallStep.answerHere.run(device)
            device.media?.refuse(.applyOffer)
            device.clearSent()

            try await device.hearJingle("session-initiate", "in", CallXML.bundle + CallXML.audio())

            #expect(device.sent == ["result", "session-terminate media-error", "finish connectivity-error"])
            #expect(device.outcome("in") == .failed)
        }

        @Test
        func `the length runs from when the media flowed`() async throws {
            let device = try CallDevice("alice@example.com/mac")
            await device.hear(.propose([.audio]), "in")
            await device.pass(.seconds(10))
            try await device.connectCall("in")
            await device.pass(.seconds(754))

            try await CallStep.hangUp.run(device)

            #expect(device.row("in")?.ending == CallEnding(outcome: .answered, problem: nil, length: .seconds(754)))
            #expect(device.service.lastEnded?.record.detail == "12:34")
        }

        @Test
        func `a proposal that bounces ends the call with what the server said`() async throws {
            let device = try CallDevice("alice@example.com/mac")
            try await device.call()
            let id = try #require(device.sentStanzas.first?.attribute("id"))
            device.clearSent()
            let from = try #require(JID.parse("bob@example.com"))
            let error = XMPPStanzaError(errorType: .cancel, condition: .itemNotFound)

            device.service.receiveCallEvent(.messageError(messageID: "other", from: from, error: error), accountID: device.accountID)
            #expect(device.phase == .proposing)
            device.service.receiveCallEvent(.messageError(messageID: id, from: from, error: error), accountID: device.accountID)
            await device.settle()

            #expect(device.row("own-1")?.ending == CallEnding(outcome: .failed, problem: .refused(text: error.displayText), length: nil))
            #expect(device.sent.isEmpty)
        }

        @Test
        func `an ended call stays ended`() async throws {
            let device = try CallDevice("alice@example.com/mac")
            try await CallStep.ring.run(device)
            let id = try #require(device.current?.id)
            try device.service.decline(id)
            device.service.hangUp(id)

            await device.hear(.retract(CallEndReason(.cancel)), "in")
            await device.hear(.propose([.audio]), "in")

            #expect(device.sent == ["ringing", "reject decline"])
            #expect(device.changes == [.began, .ended(CallEnding(outcome: .declined, problem: nil, length: nil))])
        }
    }

    // MARK: - The Device That Answers

    @MainActor
    struct Devices {
        @Test
        func `the first device to answer gets the session, and any later one is ignored`() async throws {
            let device = try CallDevice("alice@example.com/mac")
            try await device.call()

            await device.hear(.proceed, "own-1", from: "bob@example.com/mac")
            await device.hear(.proceed, "own-1", from: "bob@example.com/phone")
            await device.hear(.reject(CallEndReason(.decline)), "own-1", from: "bob@example.com/phone")
            await device.hear(.finish(CallEndReason(.success)), "own-1", from: "bob@example.com/phone")

            #expect(device.sent == ["propose", "session-initiate"])
            #expect(device.sentStanzas.last?.attribute("to") == "bob@example.com/mac")
            #expect(device.phase == .connecting)
        }

        @Test
        func `the device the caller chose keeps the call when the phone answered too`() async throws {
            let device = try CallDevice("alice@example.com/mac")
            try await CallStep.answerTwice.run(device)
            try await device.connectCall("in")

            await device.overhear(.finish(CallEndReason(.success)), "in", to: "bob@example.com/phone")
            try await CallStep.hangUp.run(device)

            #expect(device.sent == ["session-terminate success", "finish success"])
        }

        @Test(arguments: [CallMessage.Action.proceed, .reject(CallEndReason(.connectivityError))], [true, false])
        func `a device of the peer that gives up on a call another one answered leaves it running`(
            first: CallMessage.Action, isConnecting: Bool
        ) async throws {
            let device = try CallDevice("alice@example.com/mac")
            try await device.call()
            if isConnecting {
                await device.hear(.proceed, "own-1")
                await device.hear(first, "own-1", from: "bob@example.com/tablet")
            }
            try await device.connectCall("own-1")
            if !isConnecting { await device.hear(first, "own-1", from: "bob@example.com/tablet") }

            await device.hear(.finish(CallEndReason(.connectivityError)), "own-1", from: "bob@example.com/tablet")
            #expect(device.phase == .live)
            #expect(device.sent.isEmpty)

            await device.hear(.finish(CallEndReason(.success)), "own-1")
            #expect(device.outcome("own-1") == .answered)
        }

        @Test
        func `an answer that arrives twice is no answer of another device`() async throws {
            let device = try CallDevice("alice@example.com/mac")
            try await device.call()
            await device.hear(.proceed, "own-1")
            try await device.connectCall("own-1")

            await device.hear(.finish(CallEndReason(.success)), "own-1", from: "bob@example.com/new")

            #expect(device.outcome("own-1") == .answered)
        }

        @Test
        func `an offer for a call the phone answered gets no session`() async throws {
            let device = try CallDevice("alice@example.com/mac")
            try await CallStep.ring.run(device)
            await device.overhear(.proceed, "in")
            device.clearSent()

            try await device.hearJingle("session-initiate", "in", CallXML.bundle + CallXML.audio())

            #expect(device.sent == ["unknown-session"])
        }
    }

    // MARK: - The Same Person Again

    @MainActor
    struct SamePerson {
        @Test(arguments: [
            Ending(state: .ring, end: .ring, sent: ["reject expired", "ringing"], outcome: .missed),
            Ending(state: .answerHere, end: .ring, sent: ["reject expired", "finish expired", "ringing"], outcome: .failed),
            Ending(state: .run, end: .ring, sent: ["session-terminate expired", "finish expired", "ringing"], outcome: .answered)
        ] as [Ending])
        func `a new call from the same person replaces the old one, and rings`(replaced: Ending) async throws {
            let device = try CallDevice("alice@example.com/mac")
            try await replaced.state.run(device)
            device.clearSent()

            await device.hear(.propose([.audio]), "again", from: "bob@example.com/tablet")

            #expect(device.sent == replaced.sent)
            #expect(device.outcome("in") == replaced.outcome)
            #expect(device.current?.callID == "again")
            #expect(device.phase == .ringingHere)
        }

        @Test
        func `a call placed here and answered gives way to a new call of the same person`() async throws {
            let device = try CallDevice("alice@example.com/mac")
            try await device.call()
            await device.hear(.proceed, "own-1")
            device.clearSent()

            await device.hear(.propose([.audio]), "again")

            #expect(device.sent == ["session-terminate expired", "finish expired", "ringing"])
            #expect(device.current?.callID == "again")
        }

        /// Whoever is not in the contact list learns nothing of an unanswered call. In an answered one they know this device.
        @Test(arguments: [
            Ending(state: .ring, end: .doNotDisturb, sent: ["reject expired"], outcome: .missed),
            Ending(state: .run, end: .doNotDisturb, sent: ["session-terminate expired", "finish expired"], outcome: .answered),
            Ending(state: .answerHere, end: .mute, sent: ["reject expired", "finish expired"], outcome: .failed),
            Ending(state: .run, end: .mute, sent: ["session-terminate expired", "finish expired"], outcome: .answered),
            Ending(state: .ring, end: .removeContacts, sent: [], outcome: .missed),
            Ending(state: .run, end: .removeContacts, sent: ["session-terminate expired", "finish expired"], outcome: .answered)
        ] as [Ending])
        func `a new call from the same person ends the old one also when it does not ring, and can be answered`(replaced: Ending) async throws {
            let device = try CallDevice("alice@example.com/mac")
            device.accounts.services = [.relay]
            try await replaced.state.run(device)
            try await replaced.end.run(device)
            device.clearSent()

            await device.hear(.propose([.audio]), "again", from: "bob@example.com/tablet")

            #expect(device.sent == replaced.sent)
            #expect(device.outcome("in") == replaced.outcome)
            #expect(device.service.calls.map(\.phase) == [.quiet])
            #expect(device.hasClosedItsMedia)
            try await device.call()
            #expect(device.sent.last == "proceed")
            #expect(device.current?.callID == "again")
        }

        /// The caller can give up before it is known whether their call rings.
        @Test(arguments: [false, true])
        func `an earlier quiet call cannot be answered once a later one came and went`(isLookingUp: Bool) async throws {
            let device = try CallDevice("alice@example.com/mac")
            try await CallStep.quiet.run(device)
            await device.pass(.seconds(5))
            let hold = AsyncSemaphore()
            if isLookingUp { device.accounts.contactsHold = hold }
            await device.hear(.propose([.audio]), "again")
            await device.hear(.retract(CallEndReason(.cancel)), "again")
            device.accounts.contactsHold = nil
            await hold.signal()
            await device.settle()
            #expect(device.outcome("in") == .missed)

            try await device.call()

            #expect(device.sent == ["propose"])
        }

        @Test(arguments: [Duration.seconds(1), .zero])
        func `the later of two calls rings, whichever caller is looked up first`(apart: Duration) async throws {
            let device = try CallDevice("alice@example.com/mac")
            let (first, second) = (AsyncSemaphore(), AsyncSemaphore())
            device.accounts.contactsHold = first
            await device.hear(.propose([.audio]), "in")
            await device.pass(apart)
            device.accounts.contactsHold = second
            await device.hear(.propose([.audio]), "again")

            await second.signal()
            await device.settle()
            await first.signal()
            await device.settle()

            #expect(device.service.calls.map(\.callID) == ["again"])
            #expect(device.outcome("in") == .missed)
            #expect(device.sent == ["ringing"])
        }

        @Test
        func `calling someone whose call waits quietly answers it`() async throws {
            let device = try CallDevice("alice@example.com/mac")
            try await CallStep.quiet.run(device)

            try await device.call()

            #expect(device.sent == ["proceed"])
            #expect(device.current?.callID == "in")
            #expect(device.rows.count == 1)
        }

        @Test
        func `calling someone back whose call is undecided places a new call`() async throws {
            let device = try CallDevice("alice@example.com/mac")
            try await CallStep.undecided.run(device)
            device.clearSent()

            try await device.call()

            #expect(device.sent == ["propose"])
            #expect(device.service.calls.map(\.phase) == [.undecided, .proposing])
        }
    }
}

extension CallEndReason {
    var xml: String {
        "<reason xmlns='urn:xmpp:jingle:1'><\(condition.rawValue)/></reason>"
    }
}
