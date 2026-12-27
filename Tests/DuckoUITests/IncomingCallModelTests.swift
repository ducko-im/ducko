import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoUI

@MainActor
struct IncomingCallModelTests {
    private let environment: AppEnvironment
    private let accounts = StrangerCallAccounts()
    private let model: IncomingCallModel

    private var calls: CallService {
        environment.callService
    }

    init() {
        self.init(allowsMicrophone: true)
    }

    private init(allowsMicrophone: Bool) {
        self.environment = AppEnvironment(
            store: MockPersistenceStore(), transcripts: MockTranscriptStore(), credentialStore: NullCredentialStore(),
            callEngine: SilentCallEngine(allowsMicrophone: allowsMicrophone)
        )
        self.model = IncomingCallModel(environment: environment)
        environment.callService.accounts = accounts
    }

    @Test func `the panel shows and rings only while a call waits for an answer`() throws {
        #expect(model.content == nil)
        try calls.calls.append(makeCall(.ringingHere))
        let id = try #require(calls.current?.id)

        #expect(model.content?.kind == .ringing(title: "Audio call", problem: nil, canAccept: true))
        #expect(model.content?.isAudible == true)
        #expect(model.content?.announcement == "bob@example.com is calling")

        calls.update(id) { $0.isAnswering = true }
        #expect(model.content == nil)
        calls.update(id) { $0.isAnswering = false }
        calls.end(id, outcome: .missed, cause: .silent)
        #expect(model.content == nil)
    }

    @Test func `a call that is proposed with video says so`() throws {
        try calls.calls.append(makeCall(.ringingHere) { $0.media = [.audio, .video] })

        #expect(model.content?.kind == .ringing(title: "Video call", problem: nil, canAccept: true))
    }

    @Test func `accepting waits for the chat connection`() throws {
        try calls.calls.append(makeCall(.ringingHere))
        accounts.isConnected = false

        #expect(model.content?.kind == .ringing(title: "Audio call", problem: nil, canAccept: false))
    }

    @Test func `the question about the address goes when the caller gives up`() async throws {
        try calls.calls.append(makeCall(.ringingHere))
        let id = try #require(calls.current?.id)

        await model.accept(id)

        #expect(model.content?.kind == .directConnection)
        #expect(model.content?.isAudible == false)
        calls.end(id, outcome: .missed, cause: .silent)
        #expect(model.content == nil)
    }

    @Test func `answering no to the question leaves the call ringing`() async throws {
        try calls.calls.append(makeCall(.ringingHere))
        try await model.accept(#require(calls.current?.id))

        model.dismissObstacle()

        #expect(model.content?.kind == .ringing(title: "Audio call", problem: nil, canAccept: true))
    }

    @Test func `answering yes to the question takes the call`() async throws {
        try calls.calls.append(makeCall(.ringingHere))
        let id = try #require(calls.current?.id)
        await model.accept(id)
        try #require(model.content?.kind == .directConnection)

        await model.accept(id, allowsDirectConnection: true)

        #expect(calls.current?.phase == .connecting)
        #expect(model.content == nil)
    }

    /// The caller can call again between the press and its task.
    @Test func `the buttons act on the call they were shown for`() async throws {
        let shown = try makeCall(.ringingHere)
        try calls.calls.append(makeCall(.ringingHere))

        await model.accept(shown.id, allowsDirectConnection: true)
        model.decline(shown.id)

        #expect(calls.calls.map(\.phase) == [.ringingHere])
        #expect(model.content?.kind == .ringing(title: "Audio call", problem: nil, canAccept: true))
    }

    @Test func `a failure that can pass shows beside Accept, and the next call begins without it`() async throws {
        try calls.calls.append(makeCall(.ringingHere))
        accounts.services = nil
        try await model.accept(#require(calls.current?.id))

        let problem = CallError.relaysUnknown.localizedDescription
        #expect(model.content?.kind == .ringing(title: "Audio call", problem: problem, canAccept: true))

        calls.calls = try [makeCall(.ringingHere)]
        #expect(model.content?.kind == .ringing(title: "Audio call", problem: nil, canAccept: true))
    }

    @Test func `a refused microphone is told after the call ended, until the user has read it`() async throws {
        let refused = IncomingCallModelTests(allowsMicrophone: false)
        try refused.calls.calls.append(makeCall(.ringingHere))

        try await refused.model.accept(#require(refused.calls.current?.id))

        #expect(refused.calls.calls.isEmpty)
        #expect(refused.model.content?.kind == .microphoneNotAllowed)
        refused.model.dismissObstacle()
        #expect(refused.model.content == nil)
    }
}
