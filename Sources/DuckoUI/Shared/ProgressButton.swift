import SwiftUI

/// A button that keeps its title while its action is in progress: a spinner covers the hidden title, and Accessibility
/// reads the button by its title, disabled and in progress, rather than as a busy indicator.
struct ProgressButton: View {
    let title: LocalizedStringKey
    let identifier: String
    var isDisabled = false
    var isInProgress = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .opacity(isInProgress ? 0 : 1)
                .overlay {
                    if isInProgress {
                        ProgressView()
                            .controlSize(.small)
                            .accessibilityHidden(true)
                    }
                }
        }
        .accessibilityLabel(Text(title))
        .accessibilityValue(isInProgress ? Text("In progress") : Text(""))
        .disabled(isDisabled || isInProgress)
        .accessibilityIdentifier(identifier)
    }
}
