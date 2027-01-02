import DuckoCore
import SwiftUI

/// Visible in a room the user is not in while its account is connected, saying why and offering the way back in that
/// can work. A destroyed room has no way back, so it offers the way into the room that replaced it, if any. A join in
/// flight shows only in the header. The state lasts until the user is back in, so the banner has no dismiss button.
struct RoomMembershipBanner: View {
    let windowState: ChatWindowState
    /// Opens the Join Room form for a retry with another nickname or a password, or for a replacement room.
    let requestJoinDialog: (FixedRoomJoin) -> Void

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
                joinButton(for: membership)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color.orange.opacity(0.1))
            .containerAccessibilityIdentifier("room-membership-banner")
        }
    }

    @ViewBuilder
    private func joinButton(for membership: RoomMembership) -> some View {
        switch membership.rejoinOption {
        case .rejoin:
            Button("Rejoin") {
                Task { await windowState.rejoinRoom() }
            }
            .disabled(!windowState.isBookmarkListSettled)
            .accessibilityIdentifier("room-rejoin-button")
        case .joinDialog:
            joinDialogButton("Rejoin…", roomJID: windowState.jidString, nickname: retryNickname(for: membership))
                .accessibilityIdentifier("room-rejoin-button")
        case .none:
            if case let .destroyed(destruction) = membership, let replacement = destruction.replacement {
                joinDialogButton("Join…", roomJID: replacement.description, nickname: windowState.liveConversation?.roomNickname)
                    .accessibilityIdentifier("room-join-replacement-button")
            }
        }
    }

    private func joinDialogButton(_ title: String, roomJID: String, nickname: String?) -> some View {
        Button(title) {
            guard let accountID = windowState.resolvedAccountID else { return }
            requestJoinDialog(FixedRoomJoin(roomJID: roomJID, accountID: accountID, nickname: nickname))
        }
        .disabled(!windowState.isBookmarkListSettled)
    }

    /// The nickname the room refused, else the stored one.
    private func retryNickname(for membership: RoomMembership) -> String? {
        if case let .refused(refusal) = membership, let attempted = refusal.attemptedNickname {
            return attempted
        }
        return windowState.liveConversation?.roomNickname
    }

    static func message(for membership: RoomMembership) -> String {
        if case let .destroyed(destruction) = membership {
            guard let replacement = destruction.replacement else { return membership.displayText }
            return "\(membership.displayText.closedAsSentence) Replaced by \(replacement)."
        }
        return switch membership.rejoinOption {
        case .none: "\(membership.displayText.closedAsSentence) A room admin can let you back in."
        case .rejoin, .joinDialog: membership.displayText
        }
    }
}

private extension String {
    /// The text ended with a period, unless the room's own words at its end close a sentence already.
    var closedAsSentence: String {
        guard let last, !".!?…".contains(last) else { return self }
        return self + "."
    }
}
