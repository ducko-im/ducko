import SwiftUI

/// Cancel beside the primary button at the bottom right of a task's window or sheet. Escape cancels and Return presses
/// the primary button. While the primary action is in progress, its button shows a spinner in place of its title, and
/// tells Accessibility it is in progress.
struct TaskButtonRow: View {
    @Environment(\.dismiss) private var dismiss

    let primaryTitle: LocalizedStringKey
    let primaryIdentifier: String
    let isPrimaryDisabled: Bool
    var isPrimaryInProgress = false
    let primaryAction: () -> Void

    var body: some View {
        HStack {
            Spacer()

            Button("Cancel") {
                dismiss()
            }
            .keyboardShortcut(.cancelAction)

            Button(action: primaryAction) {
                Text(primaryTitle)
                    .opacity(isPrimaryInProgress ? 0 : 1)
                    .overlay {
                        if isPrimaryInProgress {
                            ProgressView()
                                .controlSize(.small)
                                .accessibilityHidden(true)
                        }
                    }
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(isPrimaryDisabled || isPrimaryInProgress)
            // The title is transparent while the spinner shows, so the button carries it and says it is busy.
            .accessibilityLabel(Text(primaryTitle))
            .accessibilityValue(isPrimaryInProgress ? Text("In progress") : Text(""))
            .accessibilityIdentifier(primaryIdentifier)
        }
    }
}

extension View {
    /// Spaces a task's button row below its grouped form. The form insets its cards by 20 points, so the button outlines
    /// end on the card edges.
    func taskButtonRowPadding() -> some View {
        padding([.horizontal, .bottom], 20)
            .padding(.top, 12)
    }
}
