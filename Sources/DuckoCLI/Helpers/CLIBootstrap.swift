import AppKit
import DuckoCore
import DuckoData
import SwiftData

struct CLIContext {
    let environment: AppEnvironment
}

@MainActor
enum CLIBootstrap {
    /// `opensBrowser` opens a sign-in through the browser in the default browser. Its page is printed either way.
    static func setUp(
        formatter: any CLIFormatter, isInteractive: Bool = false, reportsRoomJoinRefusals: Bool = false, opensBrowser: Bool = true
    ) throws -> CLIContext {
        LoggingConfiguration.bootstrap()
        let container = try ModelContainerFactory.makeContainer()
        let store = SwiftDataPersistenceStore(modelContainer: container)
        let omemoStore = SwiftDataOMEMOStore(modelContainer: container)
        let eventHandler = CLIEventHandler(formatter: formatter, isInteractive: isInteractive, reportsRoomJoinRefusals: reportsRoomJoinRefusals)

        let transcripts = FileTranscriptStore.makeDefault()
        let browserAuthorizer = LoopbackBrowserAuthorizer(openURL: opensBrowser ? openInDefaultBrowser : nil) { url in
            printToStandardError("Open this page to sign in: \(url.absoluteString)")
        }

        let environment = AppEnvironment(
            store: store,
            transcripts: transcripts,
            omemoStore: omemoStore,
            // Only a session that stays connected watches the network.
            networkPath: isInteractive ? .system : nil,
            browserAuthorizer: browserAuthorizer,
            onExternalEvent: { event, accountID in
                Task {
                    await eventHandler.handleEvent(event, isFromUntrustedDevice: false, accountID: accountID)
                }
            }
        )
        // A short-lived command that joined the account's rooms would show everyone in them a join and a leave.
        environment.bookmarksService.autoJoinEnabled = false
        // Nor does a command mark anything as read, on this Mac or on the user's other devices. What the user sent from
        // another device, or marked as displayed there, reads the chat here all the same. When a command stored such a
        // message, the app stores no second copy, so it would never move the read position for it.
        environment.readStateService.syncsReadState = false
        // Nor may it list a room in the app or change the nickname the app joins it again with.
        environment.chatService.roomJoinsAreVisits = true
        // Only a session the user can answer in holds a message back to ask about a new device.
        environment.chatService.asksAboutUndecidedDevices = isInteractive
        // A failed connect ends the command instead of retrying, so a script does not hang.
        environment.accountService.retriesFailedConnects = false
        // Plaintext messages print from their events. An encrypted one prints once stored, which a duplicate never is.
        environment.chatService.onIncomingMessage = { message, conversation in
            guard message.isEncrypted, let accountID = conversation.accountID else { return }
            Task {
                await eventHandler.handleEncryptedMessage(message, in: conversation, accountID: accountID)
            }
        }
        // An encrypted correction, retraction or reaction prints as a plaintext one's event does, once applied.
        environment.chatService.onDecryptedAmendment = { event, isFromUntrustedDevice, accountID in
            Task {
                await eventHandler.handleEvent(event, isFromUntrustedDevice: isFromUntrustedDevice, accountID: accountID)
            }
        }
        environment.chatService.onEncryptionNote = { note, conversation in
            guard let accountID = conversation.accountID else { return }
            Task {
                await eventHandler.handleEncryptionNote(note, in: conversation, accountID: accountID)
            }
        }
        printSendWarnings(of: environment.chatService, through: eventHandler)

        return CLIContext(environment: environment)
    }

    /// Both hooks are awaited, so a one-shot command prints the warning before it exits. Whether the server has its
    /// message settles only as it disconnects.
    private static func printSendWarnings(of chatService: ChatService, through eventHandler: CLIEventHandler) {
        chatService.onSendUnconfirmed = { message, conversation in
            guard let accountID = conversation.accountID else { return }
            await eventHandler.handleUnconfirmedSend(message, in: conversation, accountID: accountID)
        }
        chatService.onDevicesLeftOut = { conversation, leftOut in
            guard let accountID = conversation.accountID else { return }
            await eventHandler.handleDevicesLeftOut(leftOut, in: conversation, accountID: accountID)
        }
    }

    @Sendable
    private nonisolated static func openInDefaultBrowser(_ url: URL) {
        Task { @MainActor in
            NSWorkspace.shared.open(url)
        }
    }
}
