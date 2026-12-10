import DuckoCore
import SwiftUI

/// The rooms the Join Room window lists for its account. The rooms of the account's room service load when the
/// account is chosen, and typing filters them. Submitting the query searches the room directory and lists only its
/// results, until the query is edited again.
@MainActor @Observable
final class RoomDirectoryModel {
    /// The search field's text. Editing it ends a submitted search and returns to filtering the loaded rooms.
    var query = "" {
        didSet {
            if query != oldValue { endSearch() }
        }
    }

    private(set) var mucService: String?
    private(set) var loadedRooms: [DiscoveredRoom] = []
    private(set) var isBrowsing = false
    private(set) var browseError: String?
    /// The results of the submitted search, or nil while the loaded rooms are filtered.
    private(set) var directoryResults: [SearchedChannel]?
    private(set) var isSearching = false
    private(set) var searchError: String?
    private(set) var hasMoreResults = false
    private(set) var searchCooldown: ChannelSearchCooldown?
    private(set) var cooldownNow = ContinuousClock.now
    private var accountID: UUID?
    /// Bumped on every account switch, so a lookup from before a switch away and back is not taken as current.
    private var accountGeneration = 0
    /// Bumped on every submit, query edit and account switch, so only the current search applies what it gets back.
    private var searchToken = 0
    private var lastSearchQuery = ""
    private var lastCursor: String?

    private var keyword: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var remainingCooldownSeconds: Int? {
        searchCooldown?.remainingSeconds(at: cooldownNow)
    }

    /// The submitted search's results, else the loaded rooms whose name or address holds the query.
    var entries: [RoomDirectoryEntry] {
        if let directoryResults { return directoryResults.map(RoomDirectoryEntry.init) }
        let keyword = keyword
        guard !keyword.isEmpty else { return loadedRooms.map(RoomDirectoryEntry.init) }
        return loadedRooms
            .filter { $0.jidString.localizedStandardContains(keyword) || $0.name?.localizedStandardContains(keyword) == true }
            .map(RoomDirectoryEntry.init)
    }

    /// What the submitted search has come to, or nil while the loaded rooms are filtered.
    var searchStatus: (text: String, isError: Bool)? {
        guard let directoryResults else { return nil }
        if isSearching { return ("Searching…", false) }
        if let searchError { return (searchError, true) }
        switch directoryResults.count {
        case 0: return ("No rooms found", false)
        case 1: return ("1 room", false)
        case let count: return ("\(count) rooms", false)
        }
    }

    /// The state of the loaded rooms while they are filtered.
    var browseStatus: (text: String, isError: Bool)? {
        guard directoryResults == nil else { return nil }
        if isBrowsing { return ("Loading rooms…", false) }
        if let browseError { return (browseError, true) }
        if !keyword.isEmpty, entries.isEmpty { return ("Press Return to search the room directory.", false) }
        return nil
    }

    /// Starts over for `accountID`, whose room service, rooms and search limit are its own, and loads its rooms.
    func selectAccount(_ accountID: UUID?, environment: AppEnvironment) async {
        self.accountID = accountID
        accountGeneration &+= 1
        mucService = nil
        loadedRooms = []
        isBrowsing = false
        browseError = nil
        searchCooldown = nil
        endSearch()
        guard let accountID else { return }
        await browseRooms(accountID: accountID, environment: environment)
    }

    /// The account's room service, discovering it on first use. Kept only while the account is current, so a discovery
    /// that finishes after a switch does not stand in for the new account's service.
    func resolveMUCService(for accountID: UUID, environment: AppEnvironment) async -> String? {
        let generation = accountGeneration
        if isCurrent(generation, accountID), let mucService { return mucService }
        let discovered = await environment.chatService.discoverMUCService(accountID: accountID)
        if isCurrent(generation, accountID) { mucService = discovered }
        return discovered
    }

    /// Searches the room directory for the query. Does nothing while a search is running or the rate limit's wait
    /// lasts.
    func submitSearch(environment: AppEnvironment) {
        let keyword = keyword
        guard let accountID, !keyword.isEmpty, !isSearching, remainingCooldownSeconds == nil else { return }
        searchToken &+= 1
        directoryResults = []
        hasMoreResults = false
        lastSearchQuery = keyword
        lastCursor = nil
        runSearch(keyword: keyword, accountID: accountID, after: nil, environment: environment)
    }

    /// Fetches the submitted search's next page.
    func loadMore(environment: AppEnvironment) {
        guard let accountID, directoryResults != nil, let cursor = lastCursor, !isSearching, remainingCooldownSeconds == nil else { return }
        runSearch(keyword: lastSearchQuery, accountID: accountID, after: cursor, environment: environment)
    }

    /// Counts the rate limit's wait down, a second at a time.
    func countDownCooldown() async {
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

    private func endSearch() {
        searchToken &+= 1
        directoryResults = nil
        isSearching = false
        searchError = nil
        hasMoreResults = false
        lastCursor = nil
    }

    private func browseRooms(accountID: UUID, environment: AppEnvironment) async {
        let generation = accountGeneration
        isBrowsing = true
        defer { if isCurrent(generation, accountID) { isBrowsing = false } }
        guard let service = await resolveMUCService(for: accountID, environment: environment) else {
            if isCurrent(generation, accountID) { browseError = "No MUC service found on server" }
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
        case let .success(rooms): loadedRooms = rooms
        case let .failure(error): browseError = error.localizedDescription
        }
    }

    /// Whether a lookup started in `generation` for `accountID` may still apply its answer. The account check covers a
    /// join for an account chosen in the form before `selectAccount` switched to it.
    private func isCurrent(_ generation: Int, _ accountID: UUID) -> Bool {
        generation == accountGeneration && accountID == self.accountID
    }

    /// Runs a directory search; a search after a cursor appends its page, any other replaces the results. Each run,
    /// including a retried page, clears the error the last one left.
    private func runSearch(keyword: String, accountID: UUID, after cursor: String?, environment: AppEnvironment) {
        let token = searchToken
        isSearching = true
        searchError = nil
        Task {
            let result: Result<ChannelSearchResult, any Error>
            do {
                result = try await .success(environment.chatService.searchChannels(keyword: keyword, accountID: accountID, after: cursor))
            } catch {
                result = .failure(error)
            }
            guard token == searchToken else { return }
            isSearching = false
            applySearchResult(result, appending: cursor != nil)
        }
    }

    private func applySearchResult(_ result: Result<ChannelSearchResult, any Error>, appending: Bool) {
        switch result {
        case let .success(page):
            directoryResults = (appending ? directoryResults ?? [] : []) + page.channels
            hasMoreResults = page.hasMore
            lastCursor = page.lastCursor
        case let .failure(rateLimit as ChannelSearchRateLimit):
            // A first page the limit held back found nothing, so the loaded rooms show again during the wait.
            if !appending { directoryResults = nil }
            cooldownNow = .now
            searchCooldown = ChannelSearchCooldown(seconds: rateLimit.retryAfterSeconds, from: cooldownNow)
        case let .failure(error):
            searchError = error.localizedDescription
        }
    }
}
