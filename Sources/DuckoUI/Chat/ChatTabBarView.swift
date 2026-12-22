import AppKit
import DuckoCore
import SwiftUI

struct ChatTabBarView: View {
    @Environment(AppEnvironment.self) private var environment
    let container: ChatContainerState

    private let barHeight: CGFloat = 34
    /// Symmetric inset large enough to keep tabs clear of the window's rounded
    /// bottom corners — the bar sits at the very bottom edge, so a smaller inset
    /// lets the leading/trailing tabs run into the corner curve.
    private let horizontalInset: CGFloat = 12

    var body: some View {
        // GeometryReader takes the offered width and proposes no minimum of its
        // own, so the tab content never forces the chat window wider or blocks it
        // from shrinking — tabs are laid out within whatever width the window gives.
        GeometryReader { proxy in
            ChatTabStrip(
                container: container,
                layout: ChatTabLayout(
                    keys: container.orderedTabs,
                    barWidth: proxy.size.width - horizontalInset * 2,
                    naturalWidth: naturalWidth(for:)
                ),
                overflowLabel: overflowLabel(for:)
            )
            .padding(.horizontal, horizontalInset)
        }
        .frame(height: barHeight)
    }

    /// The font the chip label renders in, for measuring content width.
    private static let labelFont = NSFont.preferredFont(forTextStyle: .body)

    private func naturalWidth(for key: ConversationKey) -> CGFloat {
        let state = container.state(for: key)
        var textWidth = ((state?.displayName ?? key.jid) as NSString)
            .size(withAttributes: [.font: Self.labelFont]).width
        // Budget the account-disambiguation label so a duplicated tab isn't sized name-only and
        // truncated. Measured in the body font (the label renders smaller), leaving a little slack.
        if let accountLabel = accountLabel(for: key) {
            textWidth += (accountLabel as NSString).size(withAttributes: [.font: Self.labelFont]).width + 4
        }
        return textWidth.rounded(.up) + ChatTabChip.chrome
    }

    /// Account-disambiguation label for a tab, via the shared `AccountIndicator.tabLabel` gate so the
    /// width math here and the rendered `ChatTabChip` always agree on what shows.
    private func accountLabel(for key: ConversationKey) -> String? {
        AccountIndicator.tabLabel(
            for: key, conversation: container.state(for: key)?.conversation,
            accountService: environment.accountService, rosterService: environment.rosterService
        )
    }

    /// Overflow-menu row title: appends the account label for a duplicated tab so the same-JID tabs
    /// stay distinguishable in the menu, matching the visible chips.
    private func overflowLabel(for key: ConversationKey) -> String {
        let name = container.state(for: key)?.displayName ?? key.jid
        guard let accountLabel = accountLabel(for: key) else { return name }
        return "\(name) — \(accountLabel)"
    }
}
