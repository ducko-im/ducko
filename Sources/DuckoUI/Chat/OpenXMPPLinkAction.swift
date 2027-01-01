import DuckoCore
import Foundation
import SwiftUI

/// Acts on an `xmpp:` link the user clicked in Ducko, which never goes to the Mac's default app for such links.
/// Built once by the app and injected into the scenes that show links. A view that shows one account's links passes
/// `from(_:)` on, so that a click tells which account it was in.
public struct OpenXMPPLinkAction {
    private let handler: (XMPPLink, UUID?) -> Void
    private let accountID: UUID?

    /// `handler` gets the link and the account it was clicked in, which is nil where there is none, as in an imported log.
    public init(handler: @escaping (XMPPLink, UUID?) -> Void) {
        self.init(handler: handler, accountID: nil)
    }

    private init(handler: @escaping (XMPPLink, UUID?) -> Void, accountID: UUID?) {
        self.handler = handler
        self.accountID = accountID
    }

    /// The same action for links shown in `accountID`'s chats or settings.
    func from(_ accountID: UUID?) -> OpenXMPPLinkAction {
        OpenXMPPLinkAction(handler: handler, accountID: accountID)
    }

    func callAsFunction(_ link: XMPPLink) {
        handler(link, accountID)
    }
}

public extension EnvironmentValues {
    @Entry var openXMPPLink = OpenXMPPLinkAction { _, _ in }
}
