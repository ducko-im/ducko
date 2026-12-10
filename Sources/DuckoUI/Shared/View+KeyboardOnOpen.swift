import SwiftUI

extension View {
    /// Moves the keyboard with `focus` each time the view's window opens, a turn after the window first takes the
    /// keyboard. With keyboard navigation on, AppKit gives a new window's keyboard to its first control at that moment,
    /// which undoes a `defaultFocus` on a later one.
    func takesKeyboardOnOpen(_ focus: @escaping @MainActor () -> Void) -> some View {
        modifier(KeyboardOnOpen(focus: focus))
    }
}

private struct KeyboardOnOpen: ViewModifier {
    @Environment(\.appearsActive) private var appearsActive
    @State private var hasFocused = false
    let focus: @MainActor () -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: appearsActive, initial: true) {
                guard appearsActive, !hasFocused else { return }
                hasFocused = true
                Task { focus() }
            }
            .onDisappear { hasFocused = false }
    }
}
