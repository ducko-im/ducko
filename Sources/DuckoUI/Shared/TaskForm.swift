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
                Text(explanation)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .groupedFormTextInset()
                    .padding(.top, 20)
            }

            Form {
                content

                if let errorMessage {
                    Text(errorMessage)
                        .inlineErrorText()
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

extension View {
    /// Insets text above or below a grouped form so it lines up with the row text inside the form's cards, which the
    /// form insets by 20 points and its rows by 10 more.
    func groupedFormTextInset() -> some View {
        padding(.horizontal, 30)
    }

    /// Styles an error shown in place, such as below a form's fields.
    func inlineErrorText() -> some View {
        foregroundStyle(.red)
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// Draws a push button that destroys or removes something with a red label. A push button draws its bezel in a
    /// light shade of its label's color, while a tint on it or on a bordered button leaves the bezel nearly invisible.
    func destructivePushButtonStyle() -> some View {
        foregroundStyle(.red)
    }
}
