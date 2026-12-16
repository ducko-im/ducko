import Testing
@testable import DuckoCore
@testable import DuckoUI

struct AdiumOnboardingImportViewTests {
    private static func account(_ id: String, uid: String? = nil) -> AdiumAccount {
        AdiumAccount(
            id: id, service: "Jabber", uid: uid ?? "user\(id)@example.com", connectServer: nil, connectPort: nil, resource: nil,
            requireTLS: true, autoConnect: true
        )
    }

    /// An empty keychain item counts as none, so its account shows its password field.
    @Test(arguments: [("secret", "secret"), (nil, nil), ("", nil)] as [(String?, String?)])
    func `only a non-empty keychain password is used`(stored: String?, used: String?) {
        #expect(AdiumOnboardingImportView.usableKeychainPassword(stored) == used)
    }

    /// An account without a keychain password starts ticked too, with its password field to fill.
    @Test func `every discovered account starts selected`() {
        let accounts = ["1", "2"].map { Self.account($0) }

        #expect(AdiumOnboardingImportView.initialSelection(for: accounts, existing: []) == ["1", "2"])
    }

    @Test func `an account already in Ducko starts unselected, also when its address differs only in case`() {
        let accounts = [Self.account("1", uid: "Alice@Example.com"), Self.account("2", uid: "bob@example.com")]

        let selection = AdiumOnboardingImportView.initialSelection(for: accounts, existing: ["alice@example.com"])

        #expect(selection == ["2"])
        #expect(AdiumOnboardingImportView.isAdded(accounts[0], existing: ["alice@example.com"]))
    }

    /// Account ids are folder-local, so a second folder whose account reuses an id gets nothing the first folder supplied.
    @Test func `a new folder's state keeps nothing from the previous folder`() {
        let first = AdiumImportCache(accounts: [Self.account("1", uid: "old@example.com")], logSources: [], keychainPasswords: [:])
        var previous = AdiumOnboardingImportView.FolderState(cache: first, existing: [])
        previous.passwords["1"] = "typed"
        previous.plainAllowedAccountIDs = ["1"]
        previous.authErrorMessages["1"] = "The password is wrong for old@example.com."
        previous.plainRefusals["1"] = "refused"
        previous.succeededAccountIDs = ["1"]
        previous.accountResults = [.init(id: "1", jid: "old@example.com", success: true, error: nil)]

        let second = AdiumImportCache(accounts: [Self.account("1", uid: "new@example.com")], logSources: [], keychainPasswords: [:])
        let next = AdiumOnboardingImportView.FolderState(cache: second, existing: [])

        #expect(next.passwords.isEmpty)
        #expect(next.plainAllowedAccountIDs.isEmpty)
        #expect(next.authErrorMessages.isEmpty)
        #expect(next.plainRefusals.isEmpty)
        #expect(next.succeededAccountIDs.isEmpty)
        #expect(next.accountResults.isEmpty)
        #expect(next.selectedAccountIDs == ["1"])
    }

    @Test func `a new folder's state fills in the keychain's passwords`() {
        let cache = AdiumImportCache(accounts: [Self.account("1")], logSources: [], keychainPasswords: ["1": "secret"])

        #expect(AdiumOnboardingImportView.FolderState(cache: cache, existing: []).passwords == ["1": "secret"])
    }

    /// The discovery itself forgets the rejected password, so a state built from it again, as returning to the import
    /// tab does, asks for one too.
    @Test func `a rejected keychain password is not offered again, also after the state is built again`() {
        var cache: AdiumImportCache? = AdiumImportCache(
            accounts: [Self.account("1"), Self.account("2")],
            logSources: [],
            keychainPasswords: ["1": "secret", "2": "other"]
        )
        var folder = AdiumOnboardingImportView.FolderState(cache: cache, existing: [])

        folder.rejectPassword(of: "1", reason: "The password is wrong for a@example.com.", cache: &cache)

        #expect(folder.authErrorMessages == ["1": "The password is wrong for a@example.com."])
        #expect(folder.passwords == ["1": "", "2": "other"])
        #expect(cache?.keychainPasswords == ["2": "other"])
        #expect(AdiumOnboardingImportView.FolderState(cache: cache, existing: []).passwords == ["2": "other"])
    }

    struct Enablement {
        struct Case: CustomTestStringConvertible {
            let name: String
            var selected: Set<String> = []
            var withPassword: Set<String> = []
            var succeeded: Set<String> = []
            var importsHistory = true
            var logFileCount = 0
            let isEnabled: Bool

            var testDescription: String {
                name
            }
        }

        @Test(arguments: [
            Case(
                name: "a selected account without a password blocks it even with history to import",
                selected: ["1"], logFileCount: 10, isEnabled: false
            ),
            Case(name: "nothing pending, history off and no success", importsHistory: false, logFileCount: 10, isEnabled: false),
            Case(name: "history on with log files", logFileCount: 10, isEnabled: true),
            Case(name: "history on without log files and nothing pending", isEnabled: false),
            Case(name: "a selected account with its password", selected: ["1"], withPassword: ["1"], isEnabled: true),
            Case(
                name: "an earlier success with the rejected account deselected",
                selected: ["1"], withPassword: ["1"], succeeded: ["1"], importsHistory: false, isEnabled: true
            )
        ])
        func `import is enabled only with something to import and every password filled in`(_ testCase: Case) {
            let isEnabled = AdiumOnboardingImportView.isImportEnabled(
                selectedIDs: testCase.selected,
                idsWithPassword: testCase.withPassword,
                succeededIDs: testCase.succeeded,
                importsHistory: testCase.importsHistory,
                logFileCount: testCase.logFileCount
            )

            #expect(isEnabled == testCase.isEnabled)
        }
    }
}
