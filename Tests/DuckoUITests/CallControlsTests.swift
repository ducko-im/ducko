import DuckoCore
import SwiftUI
import Testing
@testable import DuckoUI

@MainActor
struct CallControlsTests {
    /// The call's row takes this width, so that the strip reaches from edge to edge in it.
    @Test func `the strip is as wide as it says`() async throws {
        let environment = try await ChatWindowFixture.make(callEngine: SilentCallEngine()).environment
        let video = CallVideoModel(environment: environment) { _, _ in AnyView(EmptyView()) }
        let strip = try CallControls(call: makeCall(.live)).environment(environment).environment(video)

        #expect(NSHostingView(rootView: strip).fittingSize.width == CallControls.width)
    }
}
