import DuckoCore
import DuckoUI
import Foundation

/// Opens every `xmpp:` link, whether clicked in Ducko or handed over by another app: in a chat, or in a window filled in
/// for the user to confirm. Never logs a link or anything from one, since links come from strangers and can hold a password.
@MainActor
final class XMPPLinkOpener {
    /// Set by the app, whose scenes alone can open windows.
    var openWindow: (_ id: String) -> Void = { _ in }
    var openChatWindow: () -> Void = {}

    private let environment: AppEnvironment
    private let chatContainer: ChatContainerState
    private let prefills: WindowPrefills
    private let showAlert: (XMPPLinkAlert) -> Void
    /// The newest link that came while no account was loaded, until there is one.
    private var waitingLink: ClickedLink?

    private struct ClickedLink {
        let link: XMPPLink
        let accountID: UUID?
    }

    init(
        environment: AppEnvironment, chatContainer: ChatContainerState, prefills: WindowPrefills,
        showAlert: @escaping (XMPPLinkAlert) -> Void = { $0.show() }
    ) {
        self.environment = environment
        self.chatContainer = chatContainer
        self.prefills = prefills
        self.showAlert = showAlert
    }

    private var hasAccounts: Bool {
        !environment.accountService.accounts.isEmpty
    }

    /// Takes the links another app opened. Only the last usable one opens.
    func receive(_ urls: [URL]) {
        if let link = urls.reversed().lazy.compactMap(XMPPLink.init(url:)).first {
            open(link, clickedIn: nil)
            return
        }
        // A launch by link opens no window by itself.
        if !hasAccounts { openWindow("contacts") }
        showAlert(.unusableLink)
    }

    /// `accountID` is the account the link was clicked in, or nil where there is none.
    func open(_ link: XMPPLink, clickedIn accountID: UUID?) {
        waitingLink = nil
        guard hasAccounts else {
            waitingLink = ClickedLink(link: link, accountID: accountID)
            // Contacts loads the accounts, or shows Welcome when there are none.
            openWindow("contacts")
            return
        }
        Task {
            guard let destination = await environment.destination(of: link, clickedIn: accountID) else {
                showAlert(.noEnabledAccount)
                return
            }
            show(destination)
        }
    }

    /// Opens the link that came before there was an account, if any. Call once there is one.
    func openWaitingLink() {
        guard let waitingLink else { return }
        open(waitingLink.link, clickedIn: waitingLink.accountID)
    }

    private func show(_ destination: XMPPLinkDestination) {
        prefills.noteOpenedLink()
        switch destination {
        case let .chat(address, accountID, draft):
            chatContainer.open(address, accountID: accountID, draft: draft)
            openChatWindow()
        case let .newChat(address, draft):
            openChatWindow()
            chatContainer.newChat(address: address, draft: draft)
        case let .addContact(address, name, group, accountID):
            prefills.contact = ContactPrefill(address: address, name: name, group: group, accountID: accountID)
            openWindow("add-contact")
        case let .joinRoom(address, nickname, password, accountID, draft):
            prefills.room = RoomPrefill(address: address, nickname: nickname, password: password, accountID: accountID, draft: draft)
            openWindow("join-room")
        }
    }
}
