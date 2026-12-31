import DuckoCore
import SwiftUI

struct BookmarkListView: View {
    private enum Field: Hashable {
        case list, addButton
    }

    @Environment(AppEnvironment.self) private var environment
    @State private var isShowingAddSheet = false
    @State private var selection: String?
    @State private var failedRemoval: FailedRemoval?
    /// Tells the window's openings apart, so a removal that fails after the window closed shows no error in the next
    /// one. The window keeps its state when it closes.
    @State private var opening = 0
    @FocusState private var focusedField: Field?

    private var rowIDs: [String] {
        environment.accountService.enabledAccounts.flatMap { account in
            environment.bookmarksService.bookmarks(accountID: account.id).map { AccountBookmark(accountID: account.id, bookmark: $0).id }
        }
    }

    /// The enabled accounts without a connection, whose bookmarks are hidden.
    private var offlineAccounts: [Account] {
        environment.accountService.enabledAccounts.filter { !environment.accountService.isConnected($0.id) }
    }

    var body: some View {
        let accounts = environment.accountService.enabledAccounts
        let bookmarksService = environment.bookmarksService
        let rowIDs = rowIDs
        let isEmpty = rowIDs.isEmpty
        let offlineAccounts = offlineAccounts
        let isOffline = isEmpty && !accounts.isEmpty && offlineAccounts.count == accounts.count
        // The offline note has nothing that takes the keyboard.
        let focusTarget: Field? = if isOffline { nil } else if isEmpty { .addButton } else { .list }
        VStack(spacing: 0) {
            // The list stays in place while it is empty. Put into the window only with the first bookmark, it would draw
            // that bookmark's account header too tall by the height of the title bar.
            List(selection: $selection) {
                if !isEmpty {
                    let sharedRooms = roomsBookmarkedOnSeveralAccounts(accounts)
                    ForEach(accounts) { account in
                        let bookmarks = bookmarksService.bookmarks(accountID: account.id)
                        if accounts.count > 1, !bookmarks.isEmpty || offlineAccounts.contains(where: { $0.id == account.id }) {
                            Section {
                                if bookmarks.isEmpty {
                                    Text("Offline")
                                        .foregroundStyle(.secondary)
                                        .selectionDisabled()
                                } else {
                                    bookmarkRows(bookmarks, accountID: account.id, sharedRooms: sharedRooms)
                                }
                            } header: {
                                Text(account.displayTitle)
                                    .singleLine()
                            }
                        } else {
                            // A section without a header still draws an empty header band above its rows.
                            bookmarkRows(bookmarks, accountID: account.id, sharedRooms: sharedRooms)
                        }
                    }
                }
            }
            .focused($focusedField, equals: .list)
            .disabled(isEmpty)
            .accessibilityHidden(isEmpty)
            .overlay {
                if isOffline {
                    ContentUnavailableView(
                        "You're Offline", systemImage: "wifi.slash", description: Text("Bookmarks can't be shown until you're connected.")
                    )
                    .containerAccessibilityIdentifier("bookmarks-offline")
                } else if isEmpty {
                    ContentUnavailableView {
                        Label("No Bookmarks", systemImage: "bookmark")
                    } description: {
                        if offlineAccounts.isEmpty {
                            Text("Add a room bookmark to auto-join on connect.")
                        } else {
                            Text("Bookmarks of \(offlineAccounts.map(\.displayTitle).formatted(.list(type: .and))) can't be shown while offline.")
                        }
                    } actions: {
                        // A toolbar button takes no keyboard focus, so the empty window offers its own.
                        Button("Add Bookmark") {
                            isShowingAddSheet = true
                        }
                        .focused($focusedField, equals: .addButton)
                        .accessibilityIdentifier("bookmarks-empty-add-button")
                    }
                }
            }

            if let failedRemoval {
                Text("\(failedRemoval.row.name): \(failedRemoval.reason)")
                    .inlineErrorText()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                    .accessibilityIdentifier("remove-bookmark-error")
            }
        }
        // The window's content identifier sits here because one on the enclosing `NavigationStack` does not reach the
        // accessibility tree.
        .containerAccessibilityIdentifier("bookmarks-window")
        .navigationTitle("Bookmarks")
        .toolbar {
            ToolbarItem {
                Button {
                    isShowingAddSheet = true
                } label: {
                    Label("Add Bookmark", systemImage: "plus")
                }
                .accessibilityIdentifier("add-bookmark-button")
            }
        }
        // Not with `defaultFocus` too: it would give the keyboard back to the list when its last row goes.
        .takesKeyboardOnOpen { focusedField = focusTarget }
        // The keyboard goes with what is shown. The button is gone once there is a bookmark, and an empty list takes no
        // keyboard.
        .onChange(of: focusTarget) { focusedField = focusTarget }
        .onChange(of: focusedField) { selectFirstRowIfNeeded(rowIDs) }
        .onChange(of: rowIDs) {
            selectFirstRowIfNeeded(rowIDs)
            // A removal that timed out can still go through.
            if let row = failedRemoval?.row, isGone(row) { failedRemoval = nil }
        }
        .onChange(of: offlineAccounts.map(\.id)) { previous, current in
            // Back online, the list itself shows whether the bookmark is still there.
            if let accountID = failedRemoval?.row.accountID, previous.contains(accountID), !current.contains(accountID) {
                failedRemoval = nil
            }
        }
        .onDisappear {
            opening += 1
            failedRemoval = nil
        }
        .sheet(isPresented: $isShowingAddSheet) {
            AddBookmarkSheet()
        }
    }

    private func bookmarkRows(_ bookmarks: [RoomBookmark], accountID: UUID, sharedRooms: Set<String>) -> some View {
        ForEach(bookmarks.map { AccountBookmark(accountID: accountID, bookmark: $0) }) { item in
            let bookmark = item.bookmark
            BookmarkRow(bookmark: bookmark) {
                removeBookmark(bookmark, accountID: accountID)
            }
            .containerAccessibilityIdentifier(AccountIndicator.qualified(
                "bookmark-row-\(bookmark.jidString)",
                accountID: accountID,
                qualify: sharedRooms.contains(bookmark.jidString),
                accountService: environment.accountService
            ))
        }
    }

    /// A list shows that it has the keyboard only through its selection, so while it has the keyboard a row stays
    /// selected.
    private func selectFirstRowIfNeeded(_ rowIDs: [String]) {
        guard focusedField == .list, !rowIDs.contains(where: { $0 == selection }) else { return }
        selection = rowIDs.first
    }

    /// Rooms whose rows need an account-qualified identifier to stay individually addressable.
    private func roomsBookmarkedOnSeveralAccounts(_ accounts: [Account]) -> Set<String> {
        let rooms = accounts.flatMap { environment.bookmarksService.bookmarks(accountID: $0.id).map(\.jidString) }
        return Set(Dictionary(grouping: rooms, by: \.self).filter { $0.value.count > 1 }.keys)
    }

    private func removeBookmark(_ bookmark: RoomBookmark, accountID: UUID) {
        failedRemoval = nil
        let row = AccountBookmark(accountID: accountID, bookmark: bookmark)
        let removalOpening = opening
        Task {
            do {
                try await environment.bookmarksService.removeBookmark(
                    jidString: bookmark.jidString, accountID: accountID
                )
            } catch {
                guard opening == removalOpening, !isGone(row) else { return }
                failedRemoval = FailedRemoval(row: row, reason: error.localizedDescription)
            }
        }
    }

    /// Whether the bookmark is no longer in the list, other than for being hidden while its account is offline.
    private func isGone(_ row: AccountBookmark) -> Bool {
        !rowIDs.contains(row.id) && !offlineAccounts.contains { $0.id == row.accountID }
    }
}

/// A row's identity across the whole list. The list flattens its sections into one table, so the same room bookmarked
/// on two accounts needs an identity per account, or both rows share one row's identifier and remove action.
private struct AccountBookmark: Identifiable {
    let accountID: UUID
    let bookmark: RoomBookmark

    var id: String {
        "\(accountID)|\(bookmark.jidString)"
    }

    /// The bookmark's name, else the room's address, on one line.
    var name: String {
        bookmark.name?.collapsedToOneLine ?? bookmark.jidString
    }
}

private struct FailedRemoval {
    let row: AccountBookmark
    let reason: String
}

private struct BookmarkRow: View {
    let bookmark: RoomBookmark
    let onRemove: () -> Void

    var body: some View {
        let name = bookmark.name?.collapsedToOneLine
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(name ?? bookmark.jidString)
                    .fontWeight(.medium)
                if name != nil {
                    Text(bookmark.jidString)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let nick = bookmark.nickname {
                    Text("Nickname: \(nick)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            if bookmark.autojoin {
                Text("autojoin")
                    .font(.caption)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.green.opacity(0.15))
                    .foregroundStyle(.green)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
            }

            Button(role: .destructive) {
                onRemove()
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .tooltip("Remove Bookmark")
            .accessibilityLabel("Remove Bookmark")
            .accessibilityIdentifier("remove-bookmark-button")
        }
        .padding(.vertical, 2)
    }
}

private struct AddBookmarkSheet: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss
    @State private var roomJID = ""
    @State private var name = ""
    @State private var nickname = ""
    @State private var autojoin = true
    @State private var password = ""
    @State private var errorMessage: String?
    @State private var selectedAccountID: UUID?
    @State private var defaultNickname = DefaultNickname()
    @FocusState private var isAddressFocused: Bool

    private var account: Account? {
        environment.accountService.enabledAccounts.first { $0.id == selectedAccountID }
    }

    var body: some View {
        TaskForm(
            explanation: nil,
            primaryTitle: "Add",
            primaryIdentifier: "add-bookmark-confirm-button",
            isPrimaryDisabled: roomJID.isEmpty || nickname.isEmpty || account == nil,
            errorMessage: errorMessage,
            errorIdentifier: "add-bookmark-error",
            primaryAction: addBookmark
        ) {
            TextField("Address", text: $roomJID, prompt: Text(verbatim: "room@conference.example.com"))
                .focused($isAddressFocused)
                .accessibilityIdentifier("bookmark-jid-field")

            AccountPicker(selection: $selectedAccountID, accessibilityID: "bookmark-account-picker")

            TextField("Name", text: $name, prompt: Text("Optional"))

            TextField("Nickname", text: $nickname)
                .accessibilityIdentifier("bookmark-nickname-field")

            SecureField("Password", text: $password, prompt: Text("Only if the room has one"))

            Toggle("Auto-join on connect", isOn: $autojoin)
                .accessibilityIdentifier("bookmark-autojoin-toggle")
        }
        .defaultFocus($isAddressFocused, true)
        .enabledAccountSelection($selectedAccountID)
        .onChange(of: nickname) { defaultNickname.noteChange(nickname) }
        .onChange(of: selectedAccountID) {
            defaultNickname.follow(localPart: account?.jid.localPart, nickname: &nickname)
        }
    }

    private func addBookmark() {
        guard let accountID = account?.id else { return }
        errorMessage = nil

        let bookmark = RoomBookmark(
            jidString: roomJID.trimmingCharacters(in: .whitespacesAndNewlines),
            name: name.isEmpty ? nil : name,
            autojoin: autojoin,
            nickname: nickname.trimmingCharacters(in: .whitespacesAndNewlines),
            password: password.isEmpty ? nil : password
        )

        Task {
            do {
                try await environment.bookmarksService.addBookmark(bookmark, accountID: accountID)
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
