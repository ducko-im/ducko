import DuckoCore
import SwiftUI

/// Changes an account's password on its server. A refused change keeps the sheet open with the error. A change that
/// fails after the sheet was dismissed goes to `onLateFailure`.
struct ChangePasswordSheet: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss

    let accountID: UUID
    /// Called with the error of a change that failed after the sheet was dismissed, which the sheet no longer shows.
    let onLateFailure: (any Error) -> Void
    @State private var newPassword = ""
    @State private var confirmPassword = ""
    @State private var errorMessage: String?
    @State private var submission = SubmissionOpenings()
    @FocusState private var isNewPasswordFocused: Bool

    var body: some View {
        TaskForm(
            explanation: nil,
            primaryTitle: "Change Password",
            primaryIdentifier: "change-password-button",
            isPrimaryDisabled: newPassword.isEmpty || newPassword != confirmPassword,
            isPrimaryInProgress: submission.isInProgress,
            errorMessage: errorMessage,
            errorIdentifier: "change-password-error",
            width: 400,
            primaryAction: changePassword
        ) {
            SecureField("New Password", text: $newPassword)
                .focused($isNewPasswordFocused)
                .accessibilityIdentifier("new-password-field")
            SecureField("Confirm", text: $confirmPassword)
                .accessibilityIdentifier("confirm-password-field")
        }
        .defaultFocus($isNewPasswordFocused, true)
        .onDisappear { submission.close() }
    }

    private func changePassword() {
        guard !newPassword.isEmpty, newPassword == confirmPassword, !submission.isInProgress else { return }
        errorMessage = nil

        let token = submission.begin()
        Task {
            defer { submission.finish(token) }
            do {
                try await environment.accountService.changePassword(accountID: accountID, newPassword: newPassword)
                if submission.isCurrent(token) { dismiss() }
            } catch {
                if submission.isCurrent(token) {
                    errorMessage = error.localizedDescription
                } else {
                    onLateFailure(error)
                }
            }
        }
    }
}
