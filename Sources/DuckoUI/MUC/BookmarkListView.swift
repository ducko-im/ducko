import DuckoCore
import SwiftUI

struct BookmarkListView: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var isShowingAddSheet = false

    var body: some View {
        let accounts = environment.accountService.enabledAccounts
        let bookmarksService = environment.bookmarksService
        Group {
            if accounts.allSatisfy({ bookmarksService.bookmarks(accountID: $0.id).isEmpty }) {
                ContentUnavailableView("No Bookmarks", systemImage: "bookmark", description: Text("Add a room bookmark to auto-join on connect."))
            } else {
                let sharedRooms = roomsBookmarkedOnSeveralAccounts(accounts)
                List {
                    ForEach(accounts) { account in
                        let bookmarks = bookmarksService.bookmarks(accountID: account.id)
                        if !bookmarks.isEmpty {
                            Section {
                                ForEach(bookmarks.map { AccountBookmark(accountID: account.id, bookmark: $0) }) { item in
                                    let bookmark = item.bookmark
                                    BookmarkRow(bookmark: bookmark) {
                                        removeBookmark(bookmark, accountID: account.id)
                                    }
                                    .containerAccessibilityIdentifier(AccountIndicator.qualified(
                                        "bookmark-row-\(bookmark.jidString)",
                                        accountID: account.id,
                                        qualify: sharedRooms.contains(bookmark.jidString),
                                        accountService: environment.accountService
                                    ))
                                }
                            } header: {
                                if accounts.count > 1 {
                                    Text(account.displayTitle)
                                        .singleLine()
                                }
                            }
                        }
                    }
                }
            }
        }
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
        .sheet(isPresented: $isShowingAddSheet) {
            AddBookmarkSheet()
        }
    }

    /// Rooms whose rows need an account-qualified identifier to stay individually addressable.
    private func roomsBookmarkedOnSeveralAccounts(_ accounts: [Account]) -> Set<String> {
        let rooms = accounts.flatMap { environment.bookmarksService.bookmarks(accountID: $0.id).map(\.jidString) }
        return Set(Dictionary(grouping: rooms, by: \.self).filter { $0.value.count > 1 }.keys)
    }

    private func removeBookmark(_ bookmark: RoomBookmark, accountID: UUID) {
        Task {
            try? await environment.bookmarksService.removeBookmark(
                jidString: bookmark.jidString, accountID: accountID
            )
        }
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
}

private struct BookmarkRow: View {
    let bookmark: RoomBookmark
    let onRemove: () -> Void

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(bookmark.name ?? bookmark.jidString)
                    .fontWeight(.medium)
                if bookmark.name != nil {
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

    private var account: Account? {
        environment.accountService.enabledAccounts.first { $0.id == selectedAccountID }
    }

    var body: some View {
        VStack(spacing: 16) {
            Text("Add Bookmark")
                .font(.headline)

            TextField("Room JID (e.g. room@conference.example.com)", text: $roomJID)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 350)
                .accessibilityIdentifier("bookmark-jid-field")

            AccountPicker(selection: $selectedAccountID, accessibilityID: "bookmark-account-picker")
                .frame(maxWidth: 350)

            TextField("Name (optional)", text: $name)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 350)

            TextField("Nickname", text: $nickname)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 350)
                .accessibilityIdentifier("bookmark-nickname-field")

            SecureField("Password (optional)", text: $password)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 350)

            Toggle("Auto-join on connect", isOn: $autojoin)
                .frame(maxWidth: 350)
                .accessibilityIdentifier("bookmark-autojoin-toggle")

            if let errorMessage {
                Text(errorMessage)
                    .foregroundStyle(.red)
                    .font(.callout)
                    .accessibilityIdentifier("add-bookmark-error")
            }

            HStack {
                Spacer()

                Button("Cancel") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button("Add") {
                    addBookmark()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(roomJID.isEmpty || nickname.isEmpty || account == nil)
                .accessibilityIdentifier("add-bookmark-confirm-button")
            }
        }
        .padding(20)
        .frame(minWidth: 400)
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
