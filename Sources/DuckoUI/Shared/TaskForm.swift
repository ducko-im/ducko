import SwiftUI

/// The layout of a task's window or sheet: an optional fixed explanation line, the fields as a grouped form with their
/// labels on the left, the error the primary action left below them, and Cancel beside the primary button at the bottom
/// right. Escape cancels and Return presses the primary button. It is `width` points wide, or as wide as its container
/// makes it when `width` is nil.
struct TaskForm<Content: View>: View {
    let explanation: LocalizedStringKey?
    let primaryTitle: LocalizedStringKey
    let primaryIdentifier: String
    let isPrimaryDisabled: Bool
    var isPrimaryInProgress = false
    var errorMessage: String?
    var errorIdentifier: String?
    var width: CGFloat? = 360
    let primaryAction: () -> Void
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let explanation {
                // Lines up with the row text inside the cards, which the grouped form insets by 20 points and its
                // rows by 10 more.
                Text(explanation)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 30)
                    .padding(.top, 20)
            }

            Form {
                content

                if let errorMessage {
                    Text(errorMessage)
                        .foregroundStyle(.red)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier(errorIdentifier ?? "")
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)

            TaskButtonRow(
                primaryTitle: primaryTitle,
                primaryIdentifier: primaryIdentifier,
                isPrimaryDisabled: isPrimaryDisabled,
                isPrimaryInProgress: isPrimaryInProgress,
                primaryAction: primaryAction
            )
            .taskButtonRowPadding()
        }
        .frame(width: width)
    }
}
