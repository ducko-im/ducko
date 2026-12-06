import DuckoCore
import SwiftUI

struct RoomJoinDialog: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss
    /// A join to try again, which fixes the room and the account.
    private let retry: RoomJoinRetry?
    /// Called once the room is joined, with the error of a bookmark update that failed after it.
    private let onJoin: (String, UUID?, (any Error)?) -> Void
    @State private var roomJID: String
    @State private var nickname: String
    @State private var selectedAccountID: UUID?
    @State private var defaultNickname: DefaultNickname
    @State private var password = ""
    @State private var errorMessage: String?
    @State private var discoveredRooms: [DiscoveredRoom] = []
    @State private var searchedChannels: [SearchedChannel] = []
    @State private var searchText = ""
    @State private var mucService: String?
    @State private var isBrowsing = false
    @State private var isSearching = false
    @State private var hasMoreResults = false
    @State private var lastSearchQuery = ""
    @State private var lastCursor: String?
    @State private var searchCooldown: ChannelSearchCooldown?
    @State private var cooldownNow = ContinuousClock.now
    /// Bumped on every account switch, so a lookup from before a switch away and back is not taken as current
    /// (see `isCurrent`).
    @State private var lookupGeneration = 0

    init(retry: RoomJoinRetry? = nil, onJoin: @escaping (String, UUID?, (any Error)?) -> Void) {
        self.retry = retry
        self.onJoin = onJoin
        _roomJID = State(initialValue: retry?.roomJID ?? "")
        _nickname = State(initialValue: retry?.nickname ?? "")
        _selectedAccountID = State(initialValue: retry?.accountID)
        _defaultNickname = State(initialValue: DefaultNickname(keeping: retry?.nickname))
    }

    private var account: Account? {
        environment.accountService.enabledAccounts.first { $0.id == selectedAccountID }
    }

    private var searchWaitSeconds: Int? {
        searchCooldown?.remainingSeconds(at: cooldownNow)
    }

    var body: some View {
        VStack(spacing: 16) {
            Text("Join Room")
                .font(.headline)

            VStack(alignment: .leading, spacing: 4) {
                TextField("Room address or JID (e.g. room@conference.example.com)", text: $roomJID)
                    .textFieldStyle(.roundedBorder)
                    .disabled(retry != nil)
                    .accessibilityIdentifier("room-jid-field")

                if !roomJID.contains("@"), let mucService {
                    Text("Service: \(mucService)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: 350)

            AccountPicker(selection: $selectedAccountID, accessibilityID: "room-join-account-picker")
                .frame(maxWidth: 350)
                .disabled(retry != nil)

            TextField("Nickname", text: $nickname)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 350)
                .accessibilityIdentifier("room-nickname-field")

            SecureField("Password (optional)", text: $password)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 350)

            if retry != nil, account == nil {
                Text("This account is no longer enabled.")
                    .foregroundStyle(.red)
                    .font(.callout)
                    .accessibilityIdentifier("join-room-account-unavailable")
            }

            if let errorMessage {
                Text(errorMessage)
                    .foregroundStyle(.red)
                    .font(.callout)
                    .accessibilityIdentifier("join-room-error")
            }

            if let searchWaitSeconds {
                Text(ChannelSearchRateLimit.waitMessage(seconds: searchWaitSeconds))
                    .foregroundStyle(.secondary)
                    .font(.callout)
                    .accessibilityIdentifier("channel-search-wait")
            }

            HStack {
                // A retry is fixed to its room, so there is nothing to look for.
                if retry == nil {
                    TextField("Search channels…", text: $searchText)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 150)
                        .onSubmit { searchChannels() }
                        .accessibilityIdentifier("channel-search-field")

                    Button("Search") {
                        searchChannels()
                    }
                    .disabled(searchText.isEmpty || isSearching || searchWaitSeconds != nil)
                    .accessibilityIdentifier("channel-search-button")

                    Button("Browse Rooms") {
                        browseRooms()
                    }
                    .disabled(isBrowsing)
                    .accessibilityIdentifier("browse-rooms-button")
                }

                Spacer()

                Button("Cancel") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button("Join") {
                    joinRoom()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(roomJID.isEmpty || nickname.isEmpty || account == nil)
                .accessibilityIdentifier("join-room-button")
            }

            if !searchedChannels.isEmpty {
                channelSearchResults
            } else if !discoveredRooms.isEmpty {
                discoveredRoomsList
            }
        }
        .padding(20)
        .frame(minWidth: 400)
        .enabledAccountSelection($selectedAccountID, isFixed: retry != nil)
        .onChange(of: nickname) { defaultNickname.noteChange(nickname) }
        .task(id: selectedAccountID) {
            // Room service, browse and channel search all answer for one account, and so does the search limit.
            lookupGeneration += 1
            mucService = nil
            discoveredRooms = []
            searchedChannels = []
            hasMoreResults = false
            lastSearchQuery = ""
            lastCursor = nil
            searchCooldown = nil
            errorMessage = nil
            isBrowsing = false
            isSearching = false
            guard let account else { return }
            defaultNickname.follow(localPart: account.jid.localPart, nickname: &nickname)
            _ = await resolveMUCService(for: account.id, generation: lookupGeneration)
        }
        .task(id: searchCooldown) {
            guard let searchCooldown else { return }
            cooldownNow = .now
            while searchCooldown.remainingSeconds(at: cooldownNow) != nil {
                do {
                    try await Task.sleep(until: searchCooldown.nextChange(after: cooldownNow), clock: .continuous)
                } catch {
                    return
                }
                cooldownNow = .now
            }
        }
    }

    // MARK: - Results Views

    private var channelSearchResults: some View {
        VStack(spacing: 4) {
            Divider()

            Text("Search Results")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            List(searchedChannels) { channel in
                HStack {
                    VStack(alignment: .leading) {
                        Text(channel.name ?? channel.jidString)
                            .fontWeight(.medium)
                        if channel.name != nil {
                            Text(channel.jidString)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Spacer()

                    if let userCount = channel.userCount {
                        Text("\(userCount) users")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    if let isOpen = channel.isOpen {
                        Text(isOpen ? "Open" : "Closed")
                            .font(.caption2)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 2)
                            .background(isOpen ? Color.green.opacity(0.2) : Color.red.opacity(0.2))
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                    }

                    Button("Join") {
                        roomJID = channel.jidString
                        joinRoom()
                    }
                }
                .containerAccessibilityIdentifier("channel-result-\(channel.jidString)")
            }
            .listStyle(.plain)
            .frame(height: 150)

            if hasMoreResults {
                Button("Load More") {
                    loadMoreResults()
                }
                .disabled(isSearching || searchWaitSeconds != nil)
            }
        }
    }

    private var discoveredRoomsList: some View {
        VStack(spacing: 4) {
            Divider()

            Text("Available Rooms")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            List(discoveredRooms) { room in
                HStack {
                    VStack(alignment: .leading) {
                        Text(room.name ?? room.jidString)
                            .fontWeight(.medium)
                        if room.name != nil {
                            Text(room.jidString)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Spacer()

                    Button("Join") {
                        roomJID = room.jidString
                        joinRoom()
                    }
                }
            }
            .listStyle(.plain)
            .frame(height: 150)
        }
    }

    // MARK: - Actions

    private func joinRoom() {
        let trimmedInput = roomJID.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedNick = nickname.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedInput.isEmpty, !trimmedNick.isEmpty else { return }
        errorMessage = nil

        guard let accountID = account?.id else { return }
        let generation = lookupGeneration

        let pw = password.isEmpty ? nil : password
        Task {
            let resolvedJID: String
            if trimmedInput.contains("@") {
                resolvedJID = trimmedInput
            } else {
                let normalized = trimmedInput.lowercased().replacingOccurrences(of: " ", with: "-")
                guard !normalized.contains("/") else {
                    errorMessage = "Room name cannot contain / characters"
                    return
                }
                // resolveMUCService sends at most a service-discovery IQ; its result
                // can't be confused for a room join echo, so awaiting before
                // waiter registration is safe.
                guard let service = await resolveMUCService(for: accountID, generation: generation) else {
                    errorMessage = "No MUC service found on server"
                    return
                }
                resolvedJID = "\(normalized)@\(service)"
            }

            guard JIDValidation.isValidUserOrRoomJID(resolvedJID) else {
                errorMessage = "Invalid room JID: \(resolvedJID)"
                return
            }

            let outcome: RoomActionOutcome
            do {
                outcome = try await environment.joinRoom(jidString: resolvedJID, nickname: trimmedNick, password: pw, accountID: accountID)
            } catch {
                errorMessage = error.localizedDescription
                return
            }

            onJoin(resolvedJID, accountID, outcome.bookmarkError)
            dismiss()
        }
    }

    /// The account's MUC service, discovering it on first use. Kept only while `generation` is current, so a discovery
    /// that finishes after a switch does not stand in for the new account's service.
    private func resolveMUCService(for accountID: UUID, generation: Int) async -> String? {
        if isCurrent(generation, accountID), let mucService { return mucService }
        let discovered = await environment.chatService.discoverMUCService(accountID: accountID)
        if isCurrent(generation, accountID) { mucService = discovered }
        return discovered
    }

    private func browseRooms() {
        guard let accountID = account?.id else { return }
        let generation = lookupGeneration
        isBrowsing = true
        searchedChannels = []
        Task {
            defer { if isCurrent(generation, accountID) { isBrowsing = false } }
            guard let service = await resolveMUCService(for: accountID, generation: generation) else {
                if isCurrent(generation, accountID) { errorMessage = "No MUC service found on server" }
                return
            }
            let result: Result<[DiscoveredRoom], any Error>
            do {
                result = try await .success(environment.chatService.discoverRooms(on: service, accountID: accountID))
            } catch {
                result = .failure(error)
            }
            guard isCurrent(generation, accountID) else { return }
            switch result {
            case let .success(rooms): discoveredRooms = rooms
            case let .failure(error): errorMessage = error.localizedDescription
            }
        }
    }

    /// Whether a lookup started in `generation` for `accountID` may still apply its answer. The account check covers
    /// the moment between choosing another account and the bump of `lookupGeneration` that follows it.
    private func isCurrent(_ generation: Int, _ accountID: UUID) -> Bool {
        generation == lookupGeneration && accountID == selectedAccountID
    }

    private func searchChannels() {
        guard let accountID = account?.id, !searchText.isEmpty, !isSearching, searchWaitSeconds == nil else { return }
        errorMessage = nil
        discoveredRooms = []
        lastSearchQuery = searchText
        lastCursor = nil
        runChannelSearch(keyword: searchText, accountID: accountID, after: nil)
    }

    private func loadMoreResults() {
        guard let accountID = account?.id, let cursor = lastCursor, !isSearching, searchWaitSeconds == nil else { return }
        runChannelSearch(keyword: lastSearchQuery, accountID: accountID, after: cursor)
    }

    /// Runs a channel search; a search after a cursor appends its page, any other replaces the results.
    private func runChannelSearch(keyword: String, accountID: UUID, after cursor: String?) {
        let generation = lookupGeneration
        isSearching = true
        Task {
            defer { if isCurrent(generation, accountID) { isSearching = false } }
            let result: Result<ChannelSearchResult, any Error>
            do {
                result = try await .success(environment.chatService.searchChannels(keyword: keyword, accountID: accountID, after: cursor))
            } catch {
                result = .failure(error)
            }
            guard isCurrent(generation, accountID) else { return }
            applySearchResult(result, appending: cursor != nil)
        }
    }

    private func applySearchResult(_ result: Result<ChannelSearchResult, any Error>, appending: Bool) {
        switch result {
        case let .success(page):
            if appending {
                searchedChannels.append(contentsOf: page.channels)
            } else {
                searchedChannels = page.channels
            }
            hasMoreResults = page.hasMore
            lastCursor = page.lastCursor
        case let .failure(rateLimit as ChannelSearchRateLimit):
            startSearchCooldown(rateLimit)
        case let .failure(error):
            errorMessage = error.localizedDescription
        }
    }

    private func startSearchCooldown(_ rateLimit: ChannelSearchRateLimit) {
        cooldownNow = .now
        searchCooldown = ChannelSearchCooldown(seconds: rateLimit.retryAfterSeconds, from: cooldownNow)
    }
}
