import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore

enum AdiumAccountDiscoveryTests {
    // MARK: - Helpers

    private static func writeAccountsPlist(_ accounts: [[String: Any]], to dir: URL) throws {
        let plist: [String: Any] = ["Accounts": accounts, "TopAccountID": 99]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: dir.appendingPathComponent("Accounts.plist"))
    }

    private static func writeAccountPrefsPlist(_ prefs: [String: Any], to dir: URL) throws {
        let data = try PropertyListSerialization.data(fromPropertyList: prefs, format: .xml, options: 0)
        try data.write(to: dir.appendingPathComponent("AccountPrefs.plist"))
    }

    // MARK: - Tests

    struct Discovery {
        @Test
        func `Discovers Jabber accounts from plists`() throws {
            try withTemporaryDirectory { dir in
                try writeAccountsPlist([
                    ["ObjectID": "1", "Service": "Jabber", "Type": "libpurple-Jabber", "UID": "alice@example.com"],
                    ["ObjectID": "2", "Service": "Jabber", "Type": "libpurple-Jabber", "UID": "bob@example.com"]
                ], to: dir)

                try writeAccountPrefsPlist([
                    "1": [
                        "Jabber:Resource": "laptop",
                        "Jabber:Require TLS": true,
                        "AutoConnect": true
                    ] as [String: Any],
                    "2": [
                        "Jabber:Resource": "phone",
                        "AutoConnect": false
                    ] as [String: Any]
                ], to: dir)

                let accounts = AdiumAccountDiscovery.discoverAccounts(at: dir)
                #expect(accounts.count == 2)

                let alice = accounts[0]
                #expect(alice.uid == "alice@example.com")
                #expect(alice.service == "Jabber")
                #expect(alice.resource == "laptop")
                #expect(alice.requireTLS == true)
                #expect(alice.autoConnect == true)
                #expect(alice.connectServer == nil)
                #expect(alice.connectPort == nil)

                let bob = accounts[1]
                #expect(bob.uid == "bob@example.com")
                #expect(bob.resource == "phone")
                #expect(bob.autoConnect == false)
            }
        }

        @Test
        func `Discovers GTalk accounts`() throws {
            try withTemporaryDirectory { dir in
                try writeAccountsPlist([
                    ["ObjectID": "1", "Service": "GTalk", "Type": "libpurple-Jabber", "UID": "user@gmail.com"]
                ], to: dir)

                let accounts = AdiumAccountDiscovery.discoverAccounts(at: dir)
                #expect(accounts.count == 1)
                #expect(accounts[0].uid == "user@gmail.com")
                #expect(accounts[0].service == "GTalk")
            }
        }

        @Test
        func `Reads connect server and port`() throws {
            try withTemporaryDirectory { dir in
                try writeAccountsPlist([
                    ["ObjectID": "1", "Service": "Jabber", "Type": "libpurple-Jabber", "UID": "alice@example.com"]
                ], to: dir)

                try writeAccountPrefsPlist([
                    "1": [
                        "Jabber:Connect Server": "xmpp.example.com",
                        "Connect Port": 5223
                    ] as [String: Any]
                ], to: dir)

                let accounts = AdiumAccountDiscovery.discoverAccounts(at: dir)
                #expect(accounts[0].connectServer == "xmpp.example.com")
                #expect(accounts[0].connectPort == 5223)
            }
        }
    }

    struct Filtering {
        /// Settings, passwords and selection are keyed by the id, so a shared one could hand one account's password to
        /// the other.
        @Test
        func `Leaves out accounts that share an ObjectID`() throws {
            try withTemporaryDirectory { dir in
                try writeAccountsPlist([
                    ["ObjectID": "1", "Service": "Jabber", "Type": "libpurple-Jabber", "UID": "alice@example.com"],
                    ["ObjectID": "1", "Service": "Jabber", "Type": "libpurple-Jabber", "UID": "mallory@example.net"],
                    ["ObjectID": "2", "Service": "Jabber", "Type": "libpurple-Jabber", "UID": "bob@example.com"]
                ], to: dir)

                #expect(AdiumAccountDiscovery.discoverAccounts(at: dir).map(\.uid) == ["bob@example.com"])
            }
        }

        @Test
        func `Filters out non-XMPP accounts`() throws {
            try withTemporaryDirectory { dir in
                try writeAccountsPlist([
                    ["ObjectID": "1", "Service": "ICQ", "Type": "libpurple-oscar-ICQ", "UID": "101494097"],
                    ["ObjectID": "2", "Service": "Jabber", "Type": "libpurple-Jabber", "UID": "alice@example.com"],
                    ["ObjectID": "3", "Service": "Facebook", "Type": "FBXMPP", "UID": "100001488283664"],
                    ["ObjectID": "4", "Service": "AIM", "Type": "libpurple-oscar-AIM", "UID": "musclerumble"]
                ], to: dir)

                let accounts = AdiumAccountDiscovery.discoverAccounts(at: dir)
                #expect(accounts.count == 1)
                #expect(accounts[0].uid == "alice@example.com")
            }
        }
    }

    struct MissingFiles {
        @Test
        func `Returns empty for missing Accounts plist`() throws {
            try withTemporaryDirectory { dir in
                let accounts = AdiumAccountDiscovery.discoverAccounts(at: dir)
                #expect(accounts.isEmpty)
            }
        }

        @Test
        func `Works without AccountPrefs plist`() throws {
            try withTemporaryDirectory { dir in
                try writeAccountsPlist([
                    ["ObjectID": "1", "Service": "Jabber", "Type": "libpurple-Jabber", "UID": "alice@example.com"]
                ], to: dir)

                let accounts = AdiumAccountDiscovery.discoverAccounts(at: dir)
                #expect(accounts.count == 1)
                #expect(accounts[0].resource == nil)
                #expect(accounts[0].connectServer == nil)
                #expect(accounts[0].requireTLS == true)
                #expect(accounts[0].autoConnect == true)
            }
        }

        @Test
        func `Defaults AutoConnect to true when the account prefs omit it`() throws {
            try withTemporaryDirectory { dir in
                try writeAccountsPlist([
                    ["ObjectID": "1", "Service": "Jabber", "Type": "libpurple-Jabber", "UID": "alice@example.com"]
                ], to: dir)
                try writeAccountPrefsPlist(["1": ["Jabber:Resource": "laptop"] as [String: Any]], to: dir)

                let accounts = AdiumAccountDiscovery.discoverAccounts(at: dir)
                #expect(accounts.count == 1)
                #expect(accounts[0].autoConnect == true)
            }
        }
    }

    struct Validation {
        @Test
        func `Rejects port number as connect server`() throws {
            try withTemporaryDirectory { dir in
                try writeAccountsPlist([
                    ["ObjectID": "1", "Service": "Jabber", "Type": "libpurple-Jabber", "UID": "alice@example.com"]
                ], to: dir)

                try writeAccountPrefsPlist([
                    "1": [
                        "Jabber:Connect Server": "5222",
                        "Connect Port": 5222
                    ] as [String: Any]
                ], to: dir)

                let accounts = AdiumAccountDiscovery.discoverAccounts(at: dir)
                #expect(accounts[0].connectServer == nil)
                #expect(accounts[0].connectPort == nil)
            }
        }

        @Test
        func `Rejects empty connect server`() throws {
            try withTemporaryDirectory { dir in
                try writeAccountsPlist([
                    ["ObjectID": "1", "Service": "Jabber", "Type": "libpurple-Jabber", "UID": "alice@example.com"]
                ], to: dir)

                try writeAccountPrefsPlist([
                    "1": [
                        "Jabber:Connect Server": ""
                    ] as [String: Any]
                ], to: dir)

                let accounts = AdiumAccountDiscovery.discoverAccounts(at: dir)
                #expect(accounts[0].connectServer == nil)
            }
        }
    }

    struct ImportableData {
        @Test
        func `An empty folder holds nothing to import`() throws {
            try withTemporaryDirectory { dir in
                #expect(!AdiumAccountDiscovery.hasImportableData(at: dir))
            }
        }

        @Test
        func `Only non-XMPP accounts hold nothing to import`() throws {
            try withTemporaryDirectory { dir in
                try writeAccountsPlist([
                    ["ObjectID": "1", "Service": "ICQ", "Type": "libpurple-oscar-ICQ", "UID": "101494097"]
                ], to: dir)

                #expect(!AdiumAccountDiscovery.hasImportableData(at: dir))
            }
        }

        @Test
        func `An XMPP account is something to import`() throws {
            try withTemporaryDirectory { dir in
                try writeAccountsPlist([
                    ["ObjectID": "1", "Service": "Jabber", "Type": "libpurple-Jabber", "UID": "alice@example.com"]
                ], to: dir)

                #expect(AdiumAccountDiscovery.hasImportableData(at: dir))
            }
        }

        @Test
        func `A Logs folder with an account's logs alone is something to import`() throws {
            try withTemporaryDirectory { dir in
                let accountLogs = dir.appendingPathComponent("Logs/Jabber.alice@example.com")
                try FileManager.default.createDirectory(at: accountLogs, withIntermediateDirectories: true)

                #expect(AdiumAccountDiscovery.hasImportableData(at: dir))
            }
        }

        /// Only a folder named `Service.UID`, with both parts, holds an account's logs, as log discovery reads them. A
        /// name starting with "." is a hidden folder, which neither lists, so its parse is pinned on its own below.
        @Test(arguments: ["Jabber.", "Archive"])
        func `A Logs folder with no account's folder holds nothing to import`(folderName: String) throws {
            try withTemporaryDirectory { dir in
                try FileManager.default.createDirectory(at: dir.appendingPathComponent("Logs/\(folderName)"), withIntermediateDirectories: true)
                try Data().write(to: dir.appendingPathComponent("Logs/Jabber.alice@example.com.txt"))

                #expect(!AdiumAccountDiscovery.hasImportableData(at: dir))
            }
        }

        @Test
        func `A log folder name splits into its service and account`() {
            let parsed = AdiumLogDiscovery.serviceAccount(fromFolderName: "Jabber.alice@example.com")
            #expect(parsed?.service == "Jabber")
            #expect(parsed?.accountUID == "alice@example.com")
        }

        @Test(arguments: ["Jabber.", ".alice@example.com", "Archive"])
        func `A log folder name without both parts names no account`(folderName: String) {
            #expect(AdiumLogDiscovery.serviceAccount(fromFolderName: folderName) == nil)
        }

        @Test
        func `An empty Logs folder holds nothing to import`() throws {
            try withTemporaryDirectory { dir in
                try FileManager.default.createDirectory(at: dir.appendingPathComponent("Logs"), withIntermediateDirectories: true)

                #expect(!AdiumAccountDiscovery.hasImportableData(at: dir))
            }
        }
    }

    struct Sorting {
        @Test
        func `Accounts are sorted by UID`() throws {
            try withTemporaryDirectory { dir in
                try writeAccountsPlist([
                    ["ObjectID": "1", "Service": "Jabber", "Type": "libpurple-Jabber", "UID": "zara@example.com"],
                    ["ObjectID": "2", "Service": "Jabber", "Type": "libpurple-Jabber", "UID": "alice@example.com"],
                    ["ObjectID": "3", "Service": "GTalk", "Type": "libpurple-Jabber", "UID": "bob@gmail.com"]
                ], to: dir)

                let accounts = AdiumAccountDiscovery.discoverAccounts(at: dir)
                #expect(accounts.map(\.uid) == ["alice@example.com", "bob@gmail.com", "zara@example.com"])
            }
        }
    }
}
