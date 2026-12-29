import DuckoCore
import SwiftUI

struct ContactRow: View {
    @Environment(AppEnvironment.self) private var environment
    let contact: Contact
    let isCompact: Bool

    private var display: ContactPresenceDisplay {
        ContactPresenceDisplay.resolve(for: contact, presenceService: environment.presenceService)
    }

    private var marks: ConversationMarks {
        ConversationMarks(contact: contact, chatService: environment.chatService)
    }

    private func activity(isMuted: Bool) -> ConversationActivitySlot {
        let jid = contact.jid.description
        return ConversationActivitySlot(
            unreadCount: environment.chatService.unreadCount(jidString: jid, accountID: contact.accountID),
            isMuted: isMuted,
            isTyping: environment.chatService.isPartnerTyping(jidString: jid, accountID: contact.accountID),
            resting: .presence(display)
        )
    }

    private var caption: ContactCaption {
        ContactCaption.resolve(for: contact, isCompact: isCompact, presenceService: environment.presenceService)
    }

    private var idleSince: Date? {
        environment.presenceService.idleSince(for: contact.jid, accountID: contact.accountID)
    }

    /// The disambiguation label shown when this contact's JID is on more than one account; nil otherwise.
    private var accountLabel: String? {
        AccountIndicator.label(
            for: contact.accountID, bareJID: contact.jid.description,
            accountService: environment.accountService, rosterService: environment.rosterService
        )
    }

    /// JID-only when unique; account-qualified when the JID is duplicated so the two same-JID rows
    /// are individually addressable by automation. Single-account users keep the plain `{jid}` id.
    private var accessibilityKey: String {
        AccountIndicator.qualified(contact.jid.description, accountID: contact.accountID, qualify: accountLabel != nil, accountService: environment.accountService)
    }

    var body: some View {
        let marks = marks
        let activity = activity(isMuted: marks.isMuted)
        HStack(spacing: 8) {
            // Laid out as wide as the dot, so the dot and name line up with the "me" header's bare dot.
            activity
                .padding(.horizontal, -ConversationActivitySlot.dotOverhang)

            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(contact.displayName)
                        .fontWeight(.medium)
                        .singleLine()

                    if let accountLabel {
                        AccountLabelText(label: accountLabel)
                            .layoutPriority(-1)
                    }

                    marks.fontWeight(.medium)
                }

                switch caption {
                case let .status(statusText):
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(joiningLines: statusText)
                            .singleLine()

                        if let idleSince {
                            IdleTimeLabel(since: idleSince, style: .symbol)
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                case .pendingApproval:
                    Text("Pending approval")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .singleLine()
                case let .lastSeen(date):
                    Text("Last seen \(date, style: .relative)")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .singleLine()
                case .none:
                    EmptyView()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if !isCompact {
                AvatarView(contact: contact)
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityValue(marks.accessibilityValue(then: activity.accessibilityDescription))
        .accessibilityIdentifier("contact-row-\(accessibilityKey)")
    }
}
