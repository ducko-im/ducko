import DuckoCore
import SwiftUI

/// The fields of a room join: Address, Account, Nickname, and Password. With a `FixedRoomJoin`, the room and the account
/// can't be changed. A `RoomPrefill` only fills the fields in. A directory lists the account's rooms above the fields,
/// and picking one fills Address.
struct JoinRoomForm: View {
    enum Field: Hashable {
        case search, nickname
    }

    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss
    private let fixedJoin: FixedRoomJoin?
    private let directory: RoomDirectoryModel?
    /// Called as a join starts. What it returns is called once the room is joined, with the error of a bookmark update
    /// that failed after the join.
    private let onJoin: () -> (String, UUID, (any Error)?) -> Void
    /// Called with the room, the account and the error of a join that failed after the form closed, which the form no
    /// longer shows.
    private let onLateFailure: (String, UUID, any Error) -> Void
    @State private var roomJID: String
    @State private var nickname: String
    @State private var selectedAccountID: UUID?
    @State private var defaultNickname: DefaultNickname
    @State private var password: String
    @State private var errorMessage: String?
    @State private var submission = SubmissionOpenings()
    @FocusState private var focusedField: Field?

    init(
        fixedJoin: FixedRoomJoin,
        onJoin: @escaping () -> (String, UUID, (any Error)?) -> Void,
        onLateFailure: @escaping (String, UUID, any Error) -> Void
    ) {
        self.init(fixedJoin: fixedJoin, prefill: nil, directory: nil, onJoin: onJoin, onLateFailure: onLateFailure)
    }

    /// A join of a room picked from `directory` or typed in, or of the room in `prefill`, which leaves the directory out.
    init(
        directory: RoomDirectoryModel,
        prefill: RoomPrefill?,
        onJoin: @escaping () -> (String, UUID, (any Error)?) -> Void,
        onLateFailure: @escaping (String, UUID, any Error) -> Void
    ) {
        self.init(fixedJoin: nil, prefill: prefill, directory: prefill == nil ? directory : nil, onJoin: onJoin, onLateFailure: onLateFailure)
    }

    private init(
        fixedJoin: FixedRoomJoin?,
        prefill: RoomPrefill?,
        directory: RoomDirectoryModel?,
        onJoin: @escaping () -> (String, UUID, (any Error)?) -> Void,
        onLateFailure: @escaping (String, UUID, any Error) -> Void
    ) {
        self.fixedJoin = fixedJoin
        self.directory = directory
        self.onJoin = onJoin
        self.onLateFailure = onLateFailure
        let nickname = fixedJoin?.nickname ?? prefill?.nickname
        _roomJID = State(initialValue: fixedJoin?.roomJID ?? prefill?.address ?? "")
        _nickname = State(initialValue: nickname ?? "")
        _selectedAccountID = State(initialValue: fixedJoin?.accountID ?? prefill?.accountID)
        _defaultNickname = State(initialValue: DefaultNickname(keeping: nickname))
        _password = State(initialValue: prefill?.password?.text ?? "")
    }

    private var account: Account? {
        environment.accountService.enabledAccounts.first { $0.id == selectedAccountID }
    }

    private var initialField: Field {
        directory == nil ? .nickname : .search
    }

    var body: some View {
        VStack(spacing: 0) {
            if let directory {
                RoomDirectoryList(model: directory, focus: $focusedField) { roomJID = $0 }

                Divider()
            }

            TaskForm(
                explanation: nil,
                primaryTitle: "Join",
                primaryIdentifier: "join-room-button",
                isPrimaryDisabled: roomJID.isEmpty || nickname.isEmpty || account == nil,
                isPrimaryInProgress: submission.isInProgress,
                errorMessage: errorMessage,
                errorIdentifier: "join-room-error",
                width: nil,
                primaryAction: joinRoom
            ) {
                TextField(text: $roomJID, prompt: Text(verbatim: "room@conference.example.com")) {
                    Text("Address")
                    if !roomJID.contains("@"), let mucService = directory?.mucService {
                        Text("Service: \(mucService)")
                    }
                }
                .disabled(fixedJoin != nil)
                .accessibilityIdentifier("room-jid-field")

                AccountPicker(selection: $selectedAccountID, accessibilityID: "room-join-account-picker")
                    .disabled(fixedJoin != nil)

                TextField("Nickname", text: $nickname)
                    .focused($focusedField, equals: .nickname)
                    .accessibilityIdentifier("room-nickname-field")

                SecureField("Password", text: $password, prompt: Text("Only if the room has one"))
                    .accessibilityIdentifier("room-password-field")

                if fixedJoin != nil, account == nil {
                    Text("This account is no longer enabled.")
                        .inlineErrorText()
                        .accessibilityIdentifier("join-room-account-unavailable")
                }
            }
        }
        .frame(width: 440)
        .defaultFocus($focusedField, initialField)
        // The kept window would otherwise reopen with the keyboard where it was when closed, such as in Password.
        .takesKeyboardOnOpen { focusedField = initialField }
        .enabledAccountSelection($selectedAccountID, isFixed: fixedJoin != nil)
        .onChange(of: nickname) { defaultNickname.noteChange(nickname) }
        .task(id: selectedAccountID) {
            errorMessage = nil
            if let account {
                defaultNickname.follow(localPart: account.jid.localPart, nickname: &nickname)
            }
            await directory?.selectAccount(account?.id, environment: environment)
        }
        // The Join Room window keeps its state when closed, so each opening starts over with no join in progress,
        // keeping only the account. The directory reloads the account's rooms as the window opens again. A prefilled form
        // is not opened again, since its window drops it with the prefill.
        .onDisappear { clearFields() }
    }

    private func clearFields() {
        submission.close()
        roomJID = fixedJoin?.roomJID ?? ""
        nickname = fixedJoin?.nickname ?? ""
        defaultNickname = DefaultNickname(keeping: fixedJoin?.nickname)
        password = ""
        errorMessage = nil
        directory?.query = ""
    }

    private func joinRoom() {
        let trimmedInput = roomJID.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedNick = nickname.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedInput.isEmpty, !trimmedNick.isEmpty, let accountID = account?.id, !submission.isInProgress else { return }
        errorMessage = nil

        let pw = password.isEmpty ? nil : password
        let token = submission.begin()
        let finishJoin = onJoin()
        Task {
            defer { submission.finish(token) }
            let fail = { (error: any Error, room: String) in showError(error, room: room, accountID: accountID, token: token) }
            let resolvedJID: String
            if trimmedInput.contains("@") {
                resolvedJID = trimmedInput
            } else {
                let normalized = trimmedInput.lowercased().replacingOccurrences(of: " ", with: "-")
                guard !normalized.contains("/") else {
                    fail(JoinRoomFailure("Room name cannot contain / characters"), trimmedInput)
                    return
                }
                // resolveMUCService sends at most a service-discovery IQ; its result
                // can't be confused for a room join echo, so awaiting before
                // waiter registration is safe.
                guard let service = await resolveMUCService(for: accountID) else {
                    fail(JoinRoomFailure("No MUC service found on server"), trimmedInput)
                    return
                }
                resolvedJID = "\(normalized)@\(service)"
            }

            guard JIDValidation.isValidUserOrRoomJID(resolvedJID) else {
                fail(JoinRoomFailure("Invalid room JID: \(resolvedJID)"), resolvedJID)
                return
            }

            let outcome: RoomActionOutcome
            do {
                outcome = try await environment.joinRoom(jidString: resolvedJID, nickname: trimmedNick, password: pw, accountID: accountID)
            } catch {
                fail(error, resolvedJID)
                return
            }

            // The room is joined even if the form closed meanwhile, so `finishJoin` still runs.
            finishJoin(resolvedJID, accountID, outcome.bookmarkError)
            if submission.isCurrent(token) { dismiss() }
        }
    }

    private func resolveMUCService(for accountID: UUID) async -> String? {
        guard let directory else { return await environment.chatService.discoverMUCService(accountID: accountID) }
        return await directory.resolveMUCService(for: accountID, environment: environment)
    }

    /// Shows `error` in the form, or hands it to `onLateFailure` once the form closed after the opening that began the
    /// join, since a later opening should not show it.
    private func showError(_ error: any Error, room: String, accountID: UUID, token: SubmissionOpenings.Token) {
        if submission.isCurrent(token) {
            errorMessage = error.localizedDescription
        } else {
            onLateFailure(room, accountID, error)
        }
    }
}

/// A join the form refuses itself, before the room is asked, worded as the form shows it.
private struct JoinRoomFailure: LocalizedError {
    let errorDescription: String?

    init(_ message: String) {
        self.errorDescription = message
    }
}
