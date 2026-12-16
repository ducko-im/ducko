import DuckoTestSupport
import SwiftUI
import Testing
@testable import DuckoUI

/// The view's `@State` behind a pending toggle, and the saves that finished.
@MainActor
private final class ToggleState {
    var pending: Bool?
    var finishedSaves: [Bool] = []
}

@MainActor
struct PendingToggleBindingTests {
    @Test func `a later click keeps its own value shown while an earlier save finishes`() async throws {
        let state = ToggleState()
        let releases = [true: AsyncSemaphore(), false: AsyncSemaphore()]
        let pending = Binding(get: { state.pending }, set: { state.pending = $0 })
        // Stored as the first click saved it, so only the pending value can show the second click.
        let toggle = Binding.pending(pending, stored: true) { value in
            await releases[value]?.wait()
            state.finishedSaves.append(value)
        }

        toggle.wrappedValue = true
        toggle.wrappedValue = false
        await releases[true]?.signal()
        try await eventually { state.finishedSaves == [true] }

        #expect(toggle.wrappedValue == false)

        await releases[false]?.signal()
        try await eventually { state.finishedSaves == [true, false] && state.pending == nil }

        #expect(toggle.wrappedValue == true)
    }
}
