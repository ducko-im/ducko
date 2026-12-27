import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

extension ExternalServicesModule.Service {
    static let relay = ExternalServicesModule.Service(
        type: .turn, host: "turn.example.com", port: 3478, transport: .udp,
        credentials: ExternalServicesModule.Credentials(username: "user", password: "secret", expires: nil)
    )
}

private let stun = ExternalServicesModule.Service(type: .stun, host: "stun.example.com", port: 3478, transport: .udp, credentials: nil)
private let hostLine = "candidate:1 1 udp 2122260223 192.0.2.99 50001 typ host generation 0"
private let relayLine = "candidate:2 1 udp 41885439 198.51.100.7 50002 typ relay raddr 192.0.2.99 rport 50001 generation 0"

/// Which addresses a call shows to whom, and what is asked before it begins.
@MainActor
struct CallServiceAccessTests {
    @Test
    func `a contact is reached directly, also when the server cannot be asked for its relays`() async throws {
        let device = try CallDevice("alice@example.com/mac")
        device.accounts.services = nil

        try await device.call()

        #expect(device.media?.networks == [CallNetworkAccess(servers: [], allowsDirectConnection: true)])
    }

    @Test(arguments: [false, true])
    func `someone outside the contact list learns only the relay's address`(isIncoming: Bool) async throws {
        let device = try CallDevice("alice@example.com/mac", contacts: [])
        device.accounts.services = [stun, .relay]
        if isIncoming {
            await device.hear(.propose([.audio]), "in")
            try await device.service.accept(#require(device.service.calls.first?.id))
            try await device.hearJingle("session-initiate", "in", CallXML.bundle + CallXML.audio())
        } else {
            try await device.call()
            await device.hear(.proceed, "own-1")
        }

        for line in [hostLine, relayLine] {
            device.media?.emit(.candidateFound(CallICECandidate(contentName: "0", line: "\(line) ufrag mac-1-1")))
        }
        await device.settle()

        #expect(device.media?.networks.map(\.allowsDirectConnection) == [false])
        #expect(device.sent.contains(isIncoming ? "session-accept" : "session-initiate"))
        let written = device.sentStanzas.map { String(decoding: XMPPStreamWriter.stanza($0), as: UTF8.self) }.joined()
        #expect(written.contains("198.51.100.7"))
        #expect(!written.contains("192.0.2.99"))
    }

    @Test
    func `without a relay the user is asked first, and nothing is claimed, sent or stored until then`() async throws {
        let device = try CallDevice("alice@example.com/mac", contacts: [])
        device.accounts.services = [stun]

        await #expect(throws: CallError.directConnectionNeedsConsent) { try await device.call() }
        #expect(device.sent.isEmpty)
        #expect(device.rows.isEmpty)
        #expect(device.engine.sessions.isEmpty)

        try await device.service.startCall(with: "bob@example.com", accountID: device.accountID, allowsDirectConnection: true)
        await device.settle()
        #expect(device.sent == ["propose"])
        #expect(device.media?.networks.map(\.allowsDirectConnection) == [true])
    }

    @Test
    func `a waiting call of someone outside the contact list is answered directly only after the user agreed`() async throws {
        let device = try CallDevice("alice@example.com/mac", contacts: [])
        device.accounts.services = [stun]
        await device.hear(.propose([.audio]), "in")
        let id = try #require(device.service.calls.first?.id)

        await #expect(throws: CallError.directConnectionNeedsConsent) { try await device.service.accept(id) }
        #expect(device.sent.isEmpty)
        #expect(device.service.calls.map(\.phase) == [.quiet])

        try await device.service.accept(id, allowsDirectConnection: true)
        await device.settle()
        #expect(device.sent == ["proceed"])
        #expect(device.media?.networks.map(\.allowsDirectConnection) == [true])
    }

    @Test
    func `the consent counts for one call`() async throws {
        let device = try CallDevice("alice@example.com/mac", contacts: [])
        try await device.service.startCall(with: "bob@example.com", accountID: device.accountID, allowsDirectConnection: true)
        try await CallStep.hangUp.run(device)

        await #expect(throws: CallError.directConnectionNeedsConsent) { try await device.call() }
    }

    @Test
    func `a server that cannot be asked is not taken for one without relays`() async throws {
        let device = try CallDevice("alice@example.com/mac", contacts: [])
        device.accounts.services = nil

        await #expect(throws: CallError.relaysUnknown) { try await device.call() }
        #expect(device.sent.isEmpty)
    }

    @Test
    func `a server that does not answer holds a call up for a few seconds only`() async throws {
        let device = try CallDevice("alice@example.com/mac")
        device.accounts.servicesHang = true
        let calling = device.press { try await $0.startCall(with: "bob@example.com", accountID: device.accountID) }
        await device.settle()
        #expect(device.sent.isEmpty)

        await device.pass(.seconds(5))

        try await calling.value
        await device.settle()
        #expect(device.sent == ["propose"])
    }

    @Test
    func `a caller who left the contact list before the user accepted is reached through the relay`() async throws {
        let device = try CallDevice("alice@example.com/mac")
        device.accounts.services = [.relay]
        await device.hear(.propose([.audio]), "in")
        device.accounts.contacts = []

        try await device.acceptCurrent()

        #expect(device.media?.networks.map(\.allowsDirectConnection) == [false])
        #expect(device.accounts.serviceRequests == 1)
    }

    @Test(arguments: [
        CallStep("the user accepts") { try await $0.acceptCurrent() },
        CallStep("the user calls back") { try await $0.call() }
    ])
    func `relays the server did not name while the call rang are asked for once more`(answer: CallStep) async throws {
        let device = try CallDevice("alice@example.com/mac")
        device.accounts.services = nil
        await device.hear(.propose([.audio]), "in")
        device.accounts.contacts = []
        device.accounts.services = [.relay]

        try await answer.run(device)

        #expect(device.sent == ["ringing", "proceed"])
        #expect(device.media?.networks.map(\.allowsDirectConnection) == [false])
        #expect(device.accounts.serviceRequests == 2)
    }

    @Test(arguments: [
        CallStep("the user is asked for the microphone") { $0.engine.allowMicrophone(true, after: $0.accounts.servicesHold); $0.accounts.servicesHold = nil },
        CallStep("the server is asked for its relays") { _ in }
    ])
    func `someone who leaves the contact list while a call is prepared is reached through the relay`(wait: CallStep) async throws {
        let device = try CallDevice("alice@example.com/mac")
        device.accounts.services = [.relay]
        let hold = AsyncSemaphore()
        device.accounts.servicesHold = hold
        try await wait.run(device)
        let calling = device.press { try await $0.startCall(with: "bob@example.com", accountID: device.accountID) }
        await device.settle()
        device.accounts.contacts = []

        await hold.signal()
        try await calling.value
        await device.settle()

        #expect(device.media?.networks.map(\.allowsDirectConnection) == [false])
    }

    @Test
    func `the loser of a tie-break answers with the access its user agreed to`() async throws {
        let device = try CallDevice("alice@example.com/mac", contacts: [], callID: { _ in "b" })
        device.accounts.services = [.relay]
        try await device.call()

        await device.hear(.propose([.audio]), "a")

        #expect(device.sent.last == "proceed")
        #expect(device.media?.networks.map(\.allowsDirectConnection) == [false, false])
    }

    // MARK: - Overtaken

    @Test
    func `a call that came in while the user was asked goes first`() async throws {
        let device = try CallDevice("alice@example.com/mac", contacts: ["bob@example.com", "carol@example.com"])
        let hold = AsyncSemaphore()
        device.engine.allowMicrophone(true, after: hold)
        let calling = device.press { try await $0.startCall(with: "bob@example.com", accountID: device.accountID) }
        await device.settle()
        await device.hear(.propose([.audio]), "in", from: "carol@example.com/phone")

        await hold.signal()

        await #expect(throws: CallError.anotherCall) { try await calling.value }
        #expect(device.sent == ["ringing"])
        #expect(device.rows.count == 1)
    }

    @Test
    func `the called person's own call that came in while the user was asked is answered`() async throws {
        let device = try CallDevice("alice@example.com/mac")
        let hold = AsyncSemaphore()
        device.engine.allowMicrophone(true, after: hold)
        let calling = device.press { try await $0.startCall(with: "bob@example.com", accountID: device.accountID) }
        await device.settle()
        await device.hear(.propose([.audio]), "in")

        await hold.signal()
        try await calling.value
        await device.settle()

        #expect(device.sent == ["ringing", "proceed"])
        #expect(device.rows.count == 1)
    }

    @Test(arguments: [
        CallStep.hear(.retract(CallEndReason(.cancel))), .hear(.propose([.audio]), "again"),
        CallStep("the phone answers") { await $0.overhear(.proceed, "in") }
    ], [CallStep.ring, .quiet])
    func `a waiting call that goes while the user answers it is not followed by a call to its caller`(overtaking: CallStep, state: CallStep) async throws {
        let device = try CallDevice("alice@example.com/mac")
        try await state.run(device)
        let hold = AsyncSemaphore()
        device.engine.allowMicrophone(true, after: hold)
        let answering = device.press { try await $0.startCall(with: "bob@example.com", accountID: device.accountID) }
        await device.settle()
        try await overtaking.run(device)

        await hold.signal()

        await #expect(throws: CallError.notRinging) { try await answering.value }
        await device.settle()
        #expect(!device.sent.contains("propose"))
        #expect(!device.sent.contains("proceed"))
    }

    @Test
    func `a waiting call that went while the user was asked is not followed by a call to its caller`() async throws {
        let device = try CallDevice("alice@example.com/mac", contacts: [])
        await device.hear(.propose([.audio]), "in")
        let id = try #require(device.service.waitingCall(of: "bob@example.com", accountID: device.accountID)?.id)
        await device.hear(.retract(CallEndReason(.cancel)), "in")

        await #expect(throws: CallError.notRinging) {
            try await device.service.startCall(with: "bob@example.com", accountID: device.accountID, answering: id, allowsDirectConnection: true)
        }

        #expect(device.sent.isEmpty)
        #expect(device.engine.microphoneRequests == 0)
    }

    @Test
    func `calling twice before the call goes out places one call, and nobody else can be called meanwhile`() async throws {
        let device = try CallDevice("alice@example.com/mac", contacts: ["bob@example.com", "carol@example.com"])
        let hold = AsyncSemaphore()
        device.engine.allowMicrophone(true, after: hold)
        let calling = device.press { try await $0.startCall(with: "bob@example.com", accountID: device.accountID) }

        #expect(device.service.isPlacing(to: "bob@example.com", accountID: device.accountID))
        #expect(device.service.isOnCall(besides: "carol@example.com", accountID: device.accountID))
        let again = device.press { try await $0.startCall(with: "bob@example.com", accountID: device.accountID) }
        await device.settle()
        await hold.signal()
        await hold.signal()
        try await calling.value
        await #expect(throws: CallError.anotherCall) { try await again.value }
        await device.settle()

        #expect(device.engine.microphoneRequests == 1)
        #expect(device.sent == ["propose"])
        #expect(!device.service.isPlacing(to: "bob@example.com", accountID: device.accountID))
    }

    @Test
    func `a call that rings stops asking for an answer while the user takes it by calling back`() async throws {
        let device = try CallDevice("alice@example.com/mac")
        await device.hear(.propose([.audio]), "in")
        #expect(device.service.ringingCall != nil)
        // Whoever left the contact list is answered without a relay only once the user agrees.
        device.accounts.contacts = []
        let hold = AsyncSemaphore()
        device.engine.allowMicrophone(true, after: hold)
        let calling = device.press { try await $0.startCall(with: "bob@example.com", accountID: device.accountID) }

        #expect(device.service.ringingCall == nil)
        await hold.signal()
        await #expect(throws: CallError.directConnectionNeedsConsent) { try await calling.value }

        #expect(device.service.ringingCall != nil)
    }

    @Test(arguments: [
        CallStep("the user is asked for the microphone") { $0.engine.allowMicrophone(true, after: $0.accounts.servicesHold); $0.accounts.servicesHold = nil },
        CallStep("the server is asked for its relays") { _ in }
    ])
    func `calling someone whose ringing call is being accepted calls nobody`(wait: CallStep) async throws {
        let device = try CallDevice("alice@example.com/mac")
        let hold = AsyncSemaphore()
        device.accounts.servicesHold = hold
        try await wait.run(device)
        await device.hear(.propose([.audio]), "in")
        let id = try #require(device.current?.id)
        let accepting = device.press { try await $0.accept(id) }
        await device.settle()
        try #require(device.current?.isAnswering == true)

        let calling = device.press { try await $0.startCall(with: "bob@example.com", accountID: device.accountID) }
        #expect(!device.service.isPlacing(to: "bob@example.com", accountID: device.accountID))
        await hold.signal()
        await hold.signal()
        await #expect(throws: CallError.anotherCall) { try await calling.value }
        try await accepting.value
        await device.settle()

        #expect(device.sent == ["ringing", "proceed"])
    }

    @Test
    func `accepting twice answers once`() async throws {
        let device = try CallDevice("alice@example.com/mac")
        await device.hear(.propose([.audio]), "in")
        let id = try #require(device.current?.id)
        let hold = AsyncSemaphore()
        device.engine.allowMicrophone(true, after: hold)
        let first = device.press { try await $0.accept(id) }

        await #expect(throws: CallError.notRinging) { try await device.service.accept(id) }
        await hold.signal()
        try await first.value
        await device.settle()

        #expect(device.sent == ["ringing", "proceed"])
    }

    @Test(arguments: [
        CallStep("the phone answers") { await $0.overhear(.proceed, "in") },
        CallStep("the caller gives up") { await $0.hear(.retract(CallEndReason(.cancel)), "in") }
    ])
    func `a call that is over by the time the user allowed the microphone is not answered`(overtaking: CallStep) async throws {
        let device = try CallDevice("alice@example.com/mac")
        await device.hear(.propose([.audio]), "in")
        let id = try #require(device.current?.id)
        let hold = AsyncSemaphore()
        device.engine.allowMicrophone(true, after: hold)
        let accepting = device.press { try await $0.accept(id) }
        await device.settle()
        try await overtaking.run(device)

        await hold.signal()

        await #expect(throws: CallError.notRinging) { try await accepting.value }
        #expect(device.sent == ["ringing"])
    }

    // MARK: - The Microphone

    @Test
    func `a call without the microphone is not placed`() async throws {
        let device = try CallDevice("alice@example.com/mac")
        device.engine.allowMicrophone(false)

        await #expect(throws: CallError.microphoneNotAllowed) { try await device.call() }

        #expect(device.sent.isEmpty)
        #expect(device.rows.isEmpty)
    }

    @Test(arguments: [
        CallStep("the user accepts") { try await $0.acceptCurrent() },
        CallStep("the user calls back") { try await $0.call() }
    ])
    func `accepting without the microphone ends the call and says why`(answer: CallStep) async throws {
        let device = try CallDevice("alice@example.com/mac")
        device.engine.allowMicrophone(false)
        await device.hear(.propose([.audio]), "in")

        await #expect(throws: CallError.microphoneNotAllowed) { try await answer.run(device) }
        await device.settle()

        #expect(device.sent == ["ringing", "reject decline"])
        #expect(device.row("in")?.ending == CallEnding(outcome: .failed, problem: .microphoneNotAllowed, length: nil))
    }

    @Test(arguments: [
        CallStep("the user accepts") { try await $0.acceptCurrent() },
        CallStep("the user calls back") { try await $0.call() }
    ])
    func `a refusal of the microphone that comes after the call's time leaves the outcome to the phone`(answer: CallStep) async throws {
        let device = try CallDevice("alice@example.com/mac")
        let hold = AsyncSemaphore()
        device.engine.allowMicrophone(false, after: hold)
        await device.hear(.propose([.audio]), "in")
        let answering = Task { try await answer.run(device) }
        await device.settle()

        await device.pass(.seconds(60))
        await hold.signal()
        await #expect(throws: CallError.microphoneNotAllowed) { try await answering.value }
        #expect(device.service.calls.map(\.phase) == [.undecided])
        await device.overhear(.proceed, "in")

        #expect(device.outcome("in") == .answeredElsewhere)
        #expect(device.sent == ["ringing"])
    }

    @Test
    func `the chosen devices serve the running call and the next one`() async throws {
        let device = try CallDevice("alice@example.com/mac")
        try await CallStep.run.run(device)
        device.service.chooseMicrophone("headset")
        #expect(device.media?.microphone == "headset")
        try await CallStep.hangUp.run(device)

        await device.hear(.propose([.audio]), "next")

        #expect(device.engine.sessions.count == 2)
        #expect(device.media?.microphone == "headset")
    }
}
