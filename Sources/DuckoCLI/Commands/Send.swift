import ArgumentParser
import DuckoCore
import DuckoXMPP

extension DuckoCLI {
    struct Send: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Send a message to a JID"
        )

        @OptionGroup var global: GlobalOptions

        @OptionGroup var accountOption: AccountOption

        @Option(name: .long, help: "Path to a file to upload and send")
        var file: String?

        @Option(name: .long, help: "Transfer method: auto, http, jingle (default: auto)")
        var method: String?

        @Argument(help: "The recipient JID, or an xmpp: link in single quotes")
        var jid: String

        @Argument(help: "The message body")
        var body: String?

        func validate() throws {
            guard file != nil || body != nil else {
                throw ValidationError("Provide a message body or --file <path>")
            }
        }

        func run() async throws {
            let formatter = global.formatter

            let recipient = try AddressArgument(jid, acceptsResource: true)
            let recipientJID = recipient.bareJID

            try await ConnectedOperation.run(formatter: formatter, account: accountOption.account) { env, selectedAccount in
                try await listingRefusedOMEMODevices(
                    sendingTo: recipientJID, accountID: selectedAccount.id, environment: env, formatter: formatter
                ) {
                    if let file {
                        let resolvedMethod = try parseTransferMethod(method)
                        let ftContext = FileTransferCLIContext(
                            accountID: selectedAccount.id, environment: env, formatter: formatter
                        )
                        let peerOverride = resolvedMethod == .jingle ? recipient.jid.description : nil
                        try await sendFileFromCLI(
                            filePath: file, recipientJID: recipientJID,
                            body: body, method: resolvedMethod,
                            peerJID: peerOverride, context: ftContext
                        )
                    } else if let body {
                        try await env.chatService.sendMessage(to: recipientJID, body: body, accountID: selectedAccount.id)

                        print(formatter.formatMessage(ChatMessage.displayPlaceholder(
                            fromJID: recipientJID.description, body: body
                        ), accountJID: selectedAccount.jid, liveSendState: nil))
                    }
                }
            }
        }
    }
}
