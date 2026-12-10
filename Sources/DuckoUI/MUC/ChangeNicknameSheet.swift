import DuckoCore
import SwiftUI

/// Changes the user's nickname in a room. The sheet stays open while it waits for the room's answer, and keeps an
/// invalid nickname, a lost connection or the room's refusal in view. It closes once the room confirms the change, or
/// once the wait ends without an answer. A change that fails after the sheet was dismissed goes to `onLateFailure`.
struct ChangeNicknameSheet: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss
    let roomJIDString: String
    let accountID: UUID?
    /// Called with the error of a change that failed after the sheet was dismissed, which the sheet no longer shows.
    private let onLateFailure: (any Error) -> Void
    @State private var nickname: String
    @State private var errorMessage: String?
    @State private var submission = SubmissionOpenings()
    @FocusState private var isNicknameFocused: Bool

    init(nickname: String, roomJIDString: String, accountID: UUID?, onLateFailure: @escaping (any Error) -> Void) {
        self.roomJIDString = roomJIDString
        self.accountID = accountID
        self.onLateFailure = onLateFailure
        _nickname = State(initialValue: nickname)
    }

    /// The nickname as it is sent. Change stays off while it is empty, since the room takes no blank nickname.
    private var trimmedNickname: String {
        nickname.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Change Nickname")
                .font(.headline)

            Text("Everyone in this room sees you by this name.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)

            TextField("Nickname", text: $nickname)
                .textFieldStyle(.roundedBorder)
                .focused($isNicknameFocused)
                .accessibilityIdentifier("change-nickname-field")
                .padding(.top, 12)

            if let errorMessage {
                Text(errorMessage)
                    .foregroundStyle(.red)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("change-nickname-error")
                    .padding(.top, 8)
            }

            TaskButtonRow(
                primaryTitle: "Change",
                primaryIdentifier: "change-nickname-button",
                isPrimaryDisabled: trimmedNickname.isEmpty || accountID == nil,
                isPrimaryInProgress: submission.isInProgress,
                primaryAction: changeNickname
            )
            .padding(.top, 16)
        }
        .padding(20)
        .frame(width: 320)
        .defaultFocus($isNicknameFocused, true)
        .onDisappear { submission.close() }
    }

    private func changeNickname() {
        let trimmed = trimmedNickname
        guard !trimmed.isEmpty, let accountID, !submission.isInProgress else { return }
        errorMessage = nil

        let token = submission.begin()
        Task {
            defer { submission.finish(token) }
            do {
                try await environment.chatService.changeRoomNickname(
                    jidString: roomJIDString,
                    newNickname: trimmed,
                    accountID: accountID
                )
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
