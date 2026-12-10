import DuckoCore
import SwiftUI

/// The search field and room list of the Join Room window. Typing filters the account's rooms, and Return searches the
/// room directory. Picking a room hands its address to `onPick`.
struct RoomDirectoryList: View {
    @Environment(AppEnvironment.self) private var environment
    @Bindable var model: RoomDirectoryModel
    let focus: FocusState<JoinRoomForm.Field?>.Binding
    let onPick: (String) -> Void
    @State private var selection: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)

                TextField("Search Rooms", text: $model.query)
                    .textFieldStyle(.plain)
                    .focused(focus, equals: .search)
                    .onSubmit { model.submitSearch(environment: environment) }
                    .accessibilityIdentifier("channel-search-field")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(.quinary, in: .rect(cornerRadius: 8))

            List(model.entries, selection: $selection) { entry in
                RoomDirectoryRow(entry: entry)
                    .containerAccessibilityIdentifier("channel-result-\(entry.jidString)")
            }
            .listStyle(.inset)
            .frame(height: 220)
            .accessibilityIdentifier("room-directory-list")

            HStack {
                status
                Spacer()
                if model.directoryResults != nil, model.hasMoreResults {
                    Button("Load More") {
                        model.loadMore(environment: environment)
                    }
                    .disabled(model.isSearching || model.remainingCooldownSeconds != nil)
                }
            }
            .font(.callout)
        }
        .padding([.horizontal, .top], 20)
        .padding(.bottom, 12)
        .onChange(of: selection) {
            if let selection { onPick(selection) }
        }
        // The window keeps its state when closed, so picking the same room after it opens again still fills Address.
        .onDisappear { selection = nil }
        .task(id: model.searchCooldown) {
            await model.countDownCooldown()
        }
    }

    @ViewBuilder private var status: some View {
        if let seconds = model.remainingCooldownSeconds {
            Text(ChannelSearchRateLimit.waitMessage(seconds: seconds))
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("channel-search-wait")
        } else if let status = model.searchStatus ?? model.browseStatus {
            Text(status.text)
                .foregroundStyle(status.isError ? Color.red : Color.secondary)
                // Only a submitted search's status carries the identifier, since the UI scripts take its absence to
                // mean no search is shown.
                .accessibilityIdentifier(model.searchStatus != nil ? "channel-search-status" : "")
        }
    }
}
