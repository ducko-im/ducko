import ArgumentParser
import DuckoCore
import DuckoXMPP
import Foundation

extension DuckoCLI {
    struct Room: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Manage multi-user chat rooms",
            subcommands: [ListRooms.self, Join.self, Members.self, Send.self],
            defaultSubcommand: ListRooms.self
        )

        struct ListRooms: AsyncParsableCommand {
            static let configuration = CommandConfiguration(
                commandName: "list",
                abstract: "Discover available rooms on a MUC service"
            )

            @OptionGroup var global: GlobalOptions

            @OptionGroup var accountOption: AccountOption

            @Option(name: .long, help: "MUC service JID (auto-discovered if omitted)")
            var service: String?

            @Option(name: [.customShort("q"), .long], help: "Search for channels by keyword (XEP-0433)")
            var search: String?

            func run() async throws {
                let formatter = global.formatter

                try await ConnectedOperation.run(formatter: formatter, account: accountOption.account) { env, selectedAccount in
                    if let search {
                        let channels = try await env.chatService.searchChannels(keyword: search, accountID: selectedAccount.id).channels
                        for channel in channels {
                            print(formatter.formatSearchedChannel(channel))
                        }
                        if channels.isEmpty {
                            print(formatter.formatEmptyResult(.channels))
                        }
                    } else {
                        let serviceJID = try await resolveMUCService(service, environment: env, accountID: selectedAccount.id)
                        let rooms = try await env.chatService.discoverRooms(on: serviceJID, accountID: selectedAccount.id)
                        printDiscoveredRooms(rooms, formatter: formatter)
                    }
                }
            }
        }

        struct Join: AsyncParsableCommand {
            static let configuration = CommandConfiguration(
                abstract: "Join a room and monitor messages"
            )

            @OptionGroup var global: GlobalOptions

            @OptionGroup var accountOption: AccountOption

            @Argument(help: ArgumentHelp(
                "The room JID, or an xmpp: link in single quotes",
                discussion: "A password in the link is used for the join. The quotes keep the shell from reading ; and ? itself, as in 'xmpp:room@conference.example.com?join;password=secret'."
            ))
            var jid: String

            @Option(name: .long, help: "Nickname to use (defaults to local part of account JID)")
            var nickname: String?

            func run() async throws {
                let formatter = global.formatter
                let room = try AddressArgument(jid)
                let roomJID = room.bareJID.description

                let prepared = try await ConnectedOperation.prepare(formatter: formatter, account: accountOption.account, isInteractive: true)
                let env = prepared.environment
                let selectedAccount = prepared.account
                let password = prepared.password

                try await ConnectedOperation.runHeld(environment: env, account: selectedAccount, password: password) {
                    let nick = nickname ?? defaultNickname(for: selectedAccount)
                    try await joinRoomForCommand(
                        roomJID, nickname: nick, password: room.password, accountID: selectedAccount.id, environment: env, formatter: formatter
                    )

                    printToStandardError("Type 'send <message>' to send, 'quit' to leave.")

                    let accountID = selectedAccount.id
                    await Task.detached {
                        await runRoomLoop(roomJID: roomJID, formatter: formatter, environment: env, accountID: accountID)
                    }.value
                }
            }
        }

        struct Members: AsyncParsableCommand {
            static let configuration = CommandConfiguration(
                abstract: "Show room occupants"
            )

            @OptionGroup var global: GlobalOptions

            @OptionGroup var accountOption: AccountOption

            @Argument(help: "The room JID")
            var jid: String

            @Option(name: .long, help: "Nickname to use (defaults to local part of account JID)")
            var nickname: String?

            func run() async throws {
                let formatter = global.formatter

                try await ConnectedOperation.run(formatter: formatter, account: accountOption.account) { env, selectedAccount in
                    let nick = nickname ?? defaultNickname(for: selectedAccount)
                    try await joinRoomForCommand(jid, nickname: nick, accountID: selectedAccount.id, environment: env, formatter: formatter)

                    await printRoomMembers(jidString: jid, accountID: selectedAccount.id, environment: env, formatter: formatter)

                    try await env.chatService.leaveRoom(jidString: jid, accountID: selectedAccount.id, forget: false)
                }
            }
        }

        struct Send: AsyncParsableCommand {
            static let configuration = CommandConfiguration(
                abstract: "Send a message to a room"
            )

            @OptionGroup var global: GlobalOptions

            @OptionGroup var accountOption: AccountOption

            @Argument(help: "The room JID")
            var jid: String

            @Argument(help: "The message body")
            var body: String

            @Option(name: .long, help: "Nickname to use (defaults to local part of account JID)")
            var nickname: String?

            func run() async throws {
                let formatter = global.formatter

                try await ConnectedOperation.run(formatter: formatter, account: accountOption.account) { env, selectedAccount in
                    let nick = nickname ?? defaultNickname(for: selectedAccount)
                    try await joinRoomForCommand(jid, nickname: nick, accountID: selectedAccount.id, environment: env, formatter: formatter)

                    guard let room = BareJID.parse(jid) else { throw CLIError.invalidJID(jid) }
                    try await listingRefusedOMEMODevices(
                        sendingTo: room, accountID: selectedAccount.id, environment: env, formatter: formatter
                    ) {
                        try await env.chatService.sendGroupMessage(to: room, body: body, accountID: selectedAccount.id)
                    }

                    try await env.chatService.leaveRoom(jidString: jid, accountID: selectedAccount.id, forget: false)
                }
            }
        }
    }
}

/// Joins `jid` for a one-shot command. The room's refusal prints as the command's own line, since the event handler runs
/// on a task the command does not wait for, and the command then exits with a failure.
@MainActor
private func joinRoomForCommand(
    _ jid: String, nickname: String, password: RedactedText? = nil, accountID: UUID, environment: AppEnvironment, formatter: any CLIFormatter
) async throws {
    do {
        try await environment.chatService.joinRoomAwaitingEcho(
            jidString: jid, nickname: nickname, password: password?.text, accountID: accountID, timeout: .seconds(15)
        )
    } catch let ChatService.ChatServiceError.roomJoinRefused(room, refusal) {
        let error = XMPPStanzaError(errorType: .cancel, condition: refusal.condition, text: refusal.text)
        if let line = formatter.formatEvent(.roomJoinRefused(room: room, nickname: refusal.attemptedNickname, error: error), accountID: accountID) {
            print(line)
        }
        throw ExitCode.failure
    }
}

private func runRoomLoop(roomJID: String, formatter: any CLIFormatter, environment: AppEnvironment, accountID: UUID) async {
    while let line = readLine() {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { continue }

        if trimmed == "quit" || trimmed == "exit" {
            break
        }

        if trimmed.hasPrefix("send ") {
            let body = String(trimmed.dropFirst(5))
            do {
                try await environment.chatService.sendGroupMessage(toJIDString: roomJID, body: body, accountID: accountID)
            } catch {
                print(formatter.formatError(error))
                guard let room = BareJID.parse(roomJID) else { continue }
                let listings = await omemoDevices(refusedWith: error, in: room, accountID: accountID, environment: environment)
                printLines(omemoDeviceLines(listings, in: room, accountID: accountID, formatter: formatter))
                printOMEMOTrustHint(for: listings)
            }
        } else {
            printToStandardError("Commands: send <message>, quit")
        }
    }

    // quit or stdin closed
    await quitSession(in: environment, accountID: accountID, currentRoom: roomJID)
}
