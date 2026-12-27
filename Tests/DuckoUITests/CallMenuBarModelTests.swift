import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoUI

@MainActor
struct CallMenuBarModelTests {
    private let service: CallService
    private let model: CallMenuBarModel

    init() async throws {
        let environment = try await ChatWindowFixture.make(callEngine: SilentCallEngine()).environment
        self.service = environment.callService
        self.model = CallMenuBarModel(environment: environment)
        try beginCall()
    }

    private func beginCall() throws {
        service.calls = try [makeCall(.live)]
    }

    /// Drags the item out of the menu bar, as SwiftUI reports it, and waits until the item changed after that.
    private func dragOut() async throws {
        try await eventually { model.isInserted }
        model.isInserted = false
        service.calls[0].isMuted.toggle()
        let symbol = service.calls[0].isMuted ? "mic.slash.fill" : "phone.fill"
        try await eventually { model.item?.symbols == [symbol] }
    }

    @Test func `an item the user dragged out stays away until the next call`() async throws {
        try await dragOut()
        #expect(!model.isInserted)

        try beginCall()
        try await eventually { model.isInserted }

        service.calls = []
        try await eventually { !model.isInserted }
    }

    @Test func `an item the user dragged out is back once they share a screen`() async throws {
        try await dragOut()
        #expect(!model.isInserted)

        service.calls[0].screen = .make(.starting)
        try await eventually { model.isInserted }
    }
}
