import AppKit

/// Why an `xmpp:` link opened nothing. It doesn't quote the link, which can hold a password or a message.
enum XMPPLinkAlert {
    case unusableLink
    case noEnabledAccount

    var title: String {
        switch self {
        case .unusableLink: "Ducko can’t open this link"
        case .noEnabledAccount: "No account is enabled"
        }
    }

    var message: String {
        switch self {
        case .unusableLink: "It has no valid address of a person or room."
        case .noEnabledAccount: "To open this link, enable an account in Settings, under Accounts."
        }
    }

    @MainActor
    func show() {
        // From the run loop, because a modal alert shown by a task holds up all other main-actor work until it closes.
        RunLoop.main.perform {
            MainActor.assumeIsolated {
                let alert = NSAlert()
                alert.messageText = title
                alert.informativeText = message
                alert.runModal()
            }
        }
    }
}
