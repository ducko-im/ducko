import DuckoCore
import SwiftUI

/// Visible in a room the user is not in while its account is connected, saying why and offering the way back in that
/// can work. A join in flight shows only in the header. The state lasts until the user is back in, so the banner has
/// no dismiss button.
struct RoomMembershipBanner: View {
    let windowState: ChatWindowState
    /// Opens the Join Room form for a retry with another nickname or a password.
    let requestJoinDialog: (RoomJoinRetry) -> Void

    var body: some View {
        if let membership = windowState.roomMembership, membership != .joined, membership != .joining {
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
                Text(Self.message(for: membership).withUnhyphenatedBreaks)
                    .font(.callout)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityLabel(Self.message(for: membership))
                rejoinButton(for: membership)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color.orange.opacity(0.1))
            .containerAccessibilityIdentifier("room-membership-banner")
        }
    }

    @ViewBuilder
    private func rejoinButton(for membership: RoomMembership) -> some View {
        switch membership.rejoinOption {
        case .rejoin:
            Button("Rejoin") {
                Task { await windowState.rejoinRoom() }
            }
            .disabled(!windowState.canRejoinRoom)
            .accessibilityIdentifier("room-rejoin-button")
        case .joinDialog:
            Button("Rejoin…") {
                guard let accountID = windowState.resolvedAccountID else { return }
                requestJoinDialog(RoomJoinRetry(roomJID: windowState.jidString, accountID: accountID, nickname: retryNickname(for: membership)))
            }
            .disabled(!windowState.canRejoinRoom)
            .accessibilityIdentifier("room-rejoin-button")
        case .none:
            EmptyView()
        }
    }

    /// The nickname the room refused, else the stored one.
    private func retryNickname(for membership: RoomMembership) -> String? {
        if case let .refused(refusal) = membership, let attempted = refusal.attemptedNickname {
            return attempted
        }
        return windowState.liveConversation?.roomNickname
    }

    static func message(for membership: RoomMembership) -> String {
        switch membership.rejoinOption {
        case .none: "\(membership.displayText). A room admin can let you back in."
        case .rejoin, .joinDialog: membership.displayText
        }
    }
}
