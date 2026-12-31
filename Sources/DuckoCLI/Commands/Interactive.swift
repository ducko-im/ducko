import ArgumentParser
import DuckoCore

extension DuckoCLI {
    struct Interactive: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Start interactive REPL mode"
        )

        @OptionGroup var global: GlobalOptions

        @OptionGroup var accountOption: AccountOption

        func run() async throws {
            let formatter = global.formatter

            // The REPL's own joins report nothing on a refusal, so a refused join prints once, as its event.
            let prepared = try await ConnectedOperation.prepare(
                formatter: formatter, account: accountOption.account, isInteractive: true, reportsRoomJoinRefusals: true
            )
            let env = prepared.environment
            await MainActor.run {
                env.bookmarksService.autoJoinEnabled = true
                env.chatService.roomJoinsAreVisits = false
            }
            let selectedAccount = prepared.account
            let password = prepared.password
            let accountJID = selectedAccount.jid

            try await ConnectedOperation.runHeld(environment: env, account: selectedAccount, password: password) {
                printToStandardError("Connected. Type 'help' for commands, 'quit' to exit.")

                // readLine() blocks, so the loop runs off the main actor.
                let accountID = selectedAccount.id
                await Task.detached {
                    await runREPL(formatter: formatter, environment: env, accountID: accountID, accountJID: accountJID)
                }.value
            }
        }
    }
}
