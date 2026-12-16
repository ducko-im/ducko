import ArgumentParser
import DuckoCore
import DuckoXMPP
import Foundation

extension DuckoCLI {
    struct Roster: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Manage the contact roster",
            subcommands: [List.self, Add.self, Remove.self, Group.self],
            defaultSubcommand: List.self
        )

        struct List: AsyncParsableCommand {
            static let configuration = CommandConfiguration(
                abstract: "List contacts"
            )

            @OptionGroup var global: GlobalOptions

            @OptionGroup var accountOption: AccountOption

            func run() async throws {
                let formatter = global.formatter

                try await ConnectedOperation.run(formatter: formatter, account: accountOption.account) { env, selectedAccount in
                    let contacts = try await env.rosterService.synchronizeRoster(accountID: selectedAccount.id)
                    guard !contacts.isEmpty else {
                        print(formatter.formatEmptyResult(.roster(accountID: selectedAccount.id)))
                        return
                    }
                    let groups = ContactGroup.grouping(contacts)
                    try await env.chatService.loadConversations(for: selectedAccount.id)
                    let (presences, conversations) = await MainActor.run {
                        let presences = Dictionary(uniqueKeysWithValues: contacts.compactMap { contact in
                            env.presenceService.presence(for: contact.jid, accountID: selectedAccount.id).map { (contact.jid, $0) }
                        })
                        return (presences, env.chatService.openConversations)
                    }

                    printRoster(groups: groups, presences: presences, conversations: conversations, formatter: formatter)
                }
            }
        }

        struct Add: AsyncParsableCommand {
            static let configuration = CommandConfiguration(
                abstract: "Add a contact to the roster"
            )

            @OptionGroup var global: GlobalOptions

            @OptionGroup var accountOption: AccountOption

            @Argument(help: "The JID to add")
            var jid: String

            @Option(name: .long, help: "Display name for the contact")
            var name: String?

            @Option(name: .long, help: "Group for the contact")
            var group: String?

            func run() async throws {
                let formatter = global.formatter

                guard let bareJID = BareJID.parse(jid) else {
                    throw CLIError.invalidJID(jid)
                }

                try await RosterCommandOutput.run(formatter: formatter) {
                    try await ConnectedOperation.run(formatter: formatter, account: accountOption.account) { env, selectedAccount in
                        let groups = group.map { [$0] } ?? []
                        return try await env.rosterService.addContact(jid: bareJID, name: name, groups: groups, accountID: selectedAccount.id)
                    }
                }
            }
        }

        struct Remove: AsyncParsableCommand {
            static let configuration = CommandConfiguration(
                abstract: "Remove a contact from the roster"
            )

            @OptionGroup var global: GlobalOptions

            @OptionGroup var accountOption: AccountOption

            @Argument(help: "The JID to remove")
            var jid: String

            func run() async throws {
                let formatter = global.formatter

                guard let bareJID = BareJID.parse(jid) else {
                    throw CLIError.invalidJID(jid)
                }

                try await RosterCommandOutput.run(formatter: formatter) {
                    try await ConnectedOperation.run(formatter: formatter, account: accountOption.account) { env, selectedAccount in
                        try await env.rosterService.removeContact(jidString: bareJID.description, accountID: selectedAccount.id)
                    }
                }
            }
        }

        struct Group: AsyncParsableCommand {
            static let configuration = CommandConfiguration(
                abstract: "Change a contact's groups"
            )

            @OptionGroup var global: GlobalOptions

            @OptionGroup var accountOption: AccountOption

            @Argument(help: "The contact's JID")
            var jid: String

            @Option(name: .customLong("set"), help: "Make this the contact's only group, or one of them when repeated")
            var set: [String] = []

            @Option(name: .customLong("add"), help: "Add the contact to this group, keeping their other groups")
            var add: [String] = []

            @Option(name: .customLong("remove"), help: "Take the contact out of this group, keeping their other groups")
            var remove: [String] = []

            @Flag(help: "Take the contact out of every group")
            var clear = false

            /// The change the options ask for, with every group name taken verbatim.
            var change: RosterGroupChange {
                if clear { return .clear }
                if !set.isEmpty { return .set(set) }
                return .edit(add: add, remove: remove)
            }

            func validate() throws {
                let operations = [!set.isEmpty, !add.isEmpty, !remove.isEmpty, clear].filter(\.self).count
                guard operations > 0 else {
                    throw ValidationError("Pass --set, --add, --remove or --clear.")
                }
                if !set.isEmpty || clear, operations > 1 {
                    throw ValidationError("\(clear ? "--clear" : "--set") can't be combined with other group options.")
                }
                if (set + add + remove).contains(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                    throw ValidationError("A group name can't be blank.")
                }
                if let name = add.first(where: remove.contains) {
                    throw ValidationError("\(name) is in both --add and --remove.")
                }
            }

            func run() async throws {
                let formatter = global.formatter

                guard let bareJID = BareJID.parse(jid) else {
                    throw CLIError.invalidJID(jid)
                }

                try await RosterCommandOutput.run(formatter: formatter) {
                    try await ConnectedOperation.run(formatter: formatter, account: accountOption.account) { env, selectedAccount in
                        _ = try await env.rosterService.synchronizeRoster(accountID: selectedAccount.id)
                        guard let contact = env.rosterService.contact(jidString: bareJID.description, accountID: selectedAccount.id) else {
                            throw CLIError.notInRoster(bareJID.description)
                        }
                        return try await env.rosterService.regroup(contact, change: change)
                    }
                }
            }
        }
    }
}
