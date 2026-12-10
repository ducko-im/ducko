import DuckoCore
import SwiftUI

struct StatusBarView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(StatusBarPreferences.self) private var preferences
    @Environment(\.openWindow) private var openWindow

    /// The account whose avatar/name/profile the header shows and whose status leads the status line (see
    /// `IdentityResolver`). Status picks apply to every enabled account, not just this one.
    private var identityAccount: Account? {
        environment.identityAccount(preferences: preferences)
    }

    /// The identity account's ID once it has reached `.connected`; `nil` while it is still connecting.
    private var connectedAccountID: UUID? {
        guard let account = identityAccount,
              case .connected? = environment.accountService.connectionStates[account.id]
        else { return nil }
        return account.id
    }

    /// The identity account's own profile, resolved per-account so switching accounts never shows the previous
    /// account's photo.
    private var ownProfile: ProfileInfo? {
        guard let accountID = identityAccount?.id else { return nil }
        return environment.profileService.ownProfile(for: accountID)
    }

    var body: some View {
        HStack(spacing: 8) {
            PresenceIndicator(status: headerPresence.status)

            VStack(alignment: .leading, spacing: 2) {
                identityName

                statusMenu
            }

            Spacer(minLength: 0)

            AvatarView(imageData: ownProfile?.photoData, name: displayName, size: 40)
                .accessibilityIdentifier("my-avatar")
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .onChange(of: connectedAccountID, initial: true) {
            guard let connectedAccountID else { return }
            preferences.heldIdentityAccountID = connectedAccountID
        }
    }

    // MARK: - Identity switcher

    @ViewBuilder
    private var identityName: some View {
        let enabledAccounts = environment.accountService.enabledAccounts
        if enabledAccounts.count > 1 {
            HeaderPullDown {
                ForEach(enabledAccounts) { account in
                    Button {
                        preferences.identityAccountID = account.id
                    } label: {
                        MenuStatusRow(
                            status: environment.presenceService.displayedPresence(for: account.id).status,
                            label: account.displayTitle,
                            mark: .none
                        )
                    }
                }
            } title: {
                Text(displayName)
                    .fontWeight(.semibold)
                    .singleLine()
            }
            .accessibilityIdentifier("identity-switcher")
        } else {
            Text(displayName)
                .fontWeight(.semibold)
                .singleLine()
        }
    }

    // MARK: - Status menu

    @ViewBuilder
    private var statusMenu: some View {
        let presences = environment.presenceService.displayedPresences()
        let label = StatusSummary.label(for: headerPresence, presences: presences)
        HeaderPullDown {
            StatusMenuSections {
                globalRows(presences: presences)
            }

            Divider()

            Button("Custom…") {
                preferences.requestCustomStatus(presence: headerPresence.status, message: headerPresence.message ?? "")
                openWindow(id: "custom-status")
            }
        } title: {
            Text(joiningLines: label)
                .font(.callout)
                .foregroundStyle(.secondary)
                .singleLine()
        }
        .accessibilityIdentifier("status-picker")
        // The custom `Menu` label doesn't surface its text as `kAXValue`, so
        // publish the current status label explicitly for VoiceOver and the UI
        // tests that read it back after a selection.
        .accessibilityValue(label)
    }

    @ViewBuilder
    private func globalRows(presences: StatusSummary.Presences) -> some View {
        GlobalStatusRows(presences: presences)

        if !preferences.savedMessages.isEmpty {
            Divider()
            ForEach(PresenceService.PresenceStatus.selectableCases, id: \.self) { status in
                ForEach(preferences.savedMessages(for: status), id: \.self) { message in
                    Button {
                        environment.applyGlobalStatus(status, message: message)
                    } label: {
                        MenuStatusRow(
                            status: status,
                            label: message,
                            mark: StatusSummary.mark(for: status, message: message, presences: presences)
                        )
                    }
                }
            }
        }
    }

    // MARK: - Computed

    private var displayName: String {
        environment.ownName(of: identityAccount)
    }

    private var headerPresence: (status: PresenceService.PresenceStatus, message: String?) {
        environment.identityPresence(preferences: preferences)
    }
}

/// A borderless header pull-down whose label is the title, a chevron, and a fill that appears on hover.
private struct HeaderPullDown<Items: View, Title: View>: View {
    @ViewBuilder let items: Items
    @ViewBuilder let title: Title
    @State private var isHovering = false

    var body: some View {
        Menu {
            items
        } label: {
            HStack(spacing: 3) {
                title
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 1)
            .padding(.horizontal, 5)
            // Transparent until hover. The negative horizontal padding below
            // cancels this inner padding for layout so the label stays aligned
            // with the rest of the header, while the hover fill still extends past it.
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color.primary.opacity(isHovering ? 0.1 : 0))
            )
            .padding(.horizontal, -5)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .onHover { isHovering = $0 }
    }
}
