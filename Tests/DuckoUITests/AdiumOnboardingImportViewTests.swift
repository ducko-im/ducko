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

        #expect(AdiumOnboardingImportView.selection(for: accounts, existing: [], deselected: []) == ["1", "2"])
    }

    @Test func `an account the user switched off is not selected`() {
        let accounts = ["1", "2"].map { Self.account($0) }

        #expect(AdiumOnboardingImportView.selection(for: accounts, existing: [], deselected: ["2"]) == ["1"])
    }

    @Test func `an account already in Ducko starts unselected, also when its address differs only in case`() {
        let accounts = [Self.account("1", uid: "Alice@Example.com"), Self.account("2", uid: "bob@example.com")]

        let selection = AdiumOnboardingImportView.selection(for: accounts, existing: ["alice@example.com"], deselected: [])

        #expect(selection == ["2"])
        #expect(AdiumOnboardingImportView.isAdded(accounts[0], existing: ["alice@example.com"]))
    }

    @Test func `a new folder's state fills in the keychain's passwords`() {
        let cache = AdiumImportCache(accounts: [Self.account("1")], logSources: [], keychainPasswords: ["1": "secret"])

        #expect(AdiumOnboardingImportView.FolderState(cache: cache, existing: []).passwords == ["1": "secret"])
    }

    /// Returning to the import tab builds the state again from the cache alone.
    @Test func `a rejected keychain password is not offered again, and its reason stays, after the state is built again`() {
        var cache = AdiumImportCache(
            accounts: [Self.account("1"), Self.account("2")],
            logSources: [],
            keychainPasswords: ["1": "secret", "2": "other"]
        )

        cache.rejectPassword(of: "1", reason: "The password is wrong for a@example.com.")

        #expect(cache.authErrorMessages == ["1": "The password is wrong for a@example.com."])
        #expect(AdiumOnboardingImportView.FolderState(cache: cache, existing: []).passwords == ["2": "other"])
    }

    @Test func `another try clears the refusals but keeps what the user allowed`() {
        var cache = AdiumImportCache(accounts: [Self.account("1"), Self.account("2")], logSources: [], keychainPasswords: [:])
        cache.rejectPassword(of: "1", reason: "The password is wrong for a@example.com.")
        cache.plainRefusals["2"] = "refused"
        cache.plainAllowedAccountIDs = ["2"]

        cache.clearRefusals()

        #expect(!cache.hasRefusals)
        #expect(cache.plainAllowedAccountIDs == ["2"])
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
