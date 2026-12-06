import SwiftUI

/// The find bar above a message list. Return steps to the next match and Shift-Return to the previous one.
struct MessageSearchBar: View {
    @Binding var text: String
    let matchTotal: Int
    /// The current match's number, counted from one, or nil while none is current.
    let currentMatchNumber: Int?
    var focusesOnAppear = true
    /// Changes whenever the field is to take the keyboard.
    var focusRequest = 0
    var showsProgress = false
    /// Whether the next match lies above the current one, as in a list searched from its end, so the upward button
    /// steps to it.
    var nextMatchIsAbove = false
    let onPrevious: () -> Void
    let onNext: () -> Void
    let onDone: () -> Void
    @FocusState private var isTextFieldFocused: Bool

    var body: some View {
        HStack(spacing: 8) {
            TextField("Search messages", text: $text)
                .textFieldStyle(.roundedBorder)
                .focused($isTextFieldFocused)
                .onAppear {
                    // Asked one turn later. On appearing, the field is not in the window yet, and asked then, it does
                    // not get the keyboard.
                    if focusesOnAppear { Task { isTextFieldFocused = true } }
                }
                .onChange(of: focusRequest) { isTextFieldFocused = true }
                // `onSubmit` cannot tell Shift-Return apart, so that one is caught as a key press before it submits.
                .onSubmit(onNext)
                .onKeyPress(keys: [.return, .keypadEnter], phases: .down) { keyPress in
                    guard keyPress.modifiers.contains(.shift) else { return .ignored }
                    onPrevious()
                    return .handled
                }
                .onExitCommand(perform: onDone)
                .accessibilityIdentifier("message-search-field")

            if showsProgress {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityIdentifier("message-search-progress")
            }

            if matchTotal > 0 {
                Text(currentMatchNumber.map { "\($0)/\(matchTotal)" } ?? "\(matchTotal)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .accessibilityIdentifier("message-search-count")

                let next = (title: "Next Match", action: onNext)
                let previous = (title: "Previous Match", action: onPrevious)
                let (upward, downward) = nextMatchIsAbove ? (next, previous) : (previous, next)

                Button(upward.title, systemImage: "chevron.up", action: upward.action)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)

                Button(downward.title, systemImage: "chevron.down", action: downward.action)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
            }

            Button("Done", action: onDone)
                .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color(.windowBackgroundColor))
        .containerAccessibilityIdentifier("message-search-bar")
    }
}
