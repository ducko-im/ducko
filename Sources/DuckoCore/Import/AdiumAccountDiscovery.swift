import Foundation

/// Reads Adium's plist files to discover configured XMPP accounts and their settings.
public enum AdiumAccountDiscovery {
    /// Default Adium user profile path.
    public static let defaultUserURL = FileManager.default
        .homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Adium 2.0/Users/Default")

    /// Discovers XMPP accounts from Adium's Accounts.plist and AccountPrefs.plist.
    ///
    /// Only returns Jabber and GTalk accounts (services that use valid XMPP JIDs). An account whose `ObjectID` another
    /// account shares is left out, since its settings, password and selection are keyed by that id and could attach
    /// to the other account. Adium never repeats one.
    public static func discoverAccounts(at userDirectoryURL: URL = defaultUserURL) -> [AdiumAccount] {
        let accountsURL = userDirectoryURL.appendingPathComponent("Accounts.plist")
        guard let data = try? Data(contentsOf: accountsURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let accounts = plist["Accounts"] as? [[String: Any]]
        else {
            return []
        }

        let prefs = loadAccountPrefs(at: userDirectoryURL)
        let objectIDCounts = accounts.reduce(into: [String: Int]()) { counts, dict in
            if let objectID = dict["ObjectID"] as? String { counts[objectID, default: 0] += 1 }
        }

        return accounts.compactMap { dict -> AdiumAccount? in
            guard let objectID = dict["ObjectID"] as? String, objectIDCounts[objectID] == 1,
                  let service = dict["Service"] as? String,
                  let uid = dict["UID"] as? String
            else {
                return nil
            }

            let normalizedService = service.lowercased()
            guard normalizedService == "jabber" || normalizedService == "gtalk" else {
                return nil
            }

            let accountPrefs = prefs[objectID] as? [String: Any]
            let connectServer = validHostname(accountPrefs?["Jabber:Connect Server"] as? String)
            let connectPort: Int? = connectServer != nil ? accountPrefs?["Connect Port"] as? Int : nil
            let resource = accountPrefs?["Jabber:Resource"] as? String
            let requireTLS = accountPrefs?["Jabber:Require TLS"] as? Bool ?? true
            let autoConnect = accountPrefs?["AutoConnect"] as? Bool ?? true

            return AdiumAccount(
                id: objectID,
                service: service,
                uid: uid,
                connectServer: connectServer,
                connectPort: connectPort,
                resource: resource,
                requireTLS: requireTLS,
                autoConnect: autoConnect
            )
        }.sorted { $0.uid < $1.uid }
    }

    /// Whether the Adium user folder lists an XMPP account or holds an account's logs. It reads only the account plists
    /// and lists the `Logs` folder, so it neither reads the Keychain nor walks the logs.
    public static func hasImportableData(at userDirectoryURL: URL = defaultUserURL) -> Bool {
        !discoverAccounts(at: userDirectoryURL).isEmpty || holdsAccountLogs(userDirectoryURL.appendingPathComponent("Logs"))
    }

    /// Whether `logsURL` holds a folder named like an account's logs, as `AdiumLogDiscovery` reads them.
    private static func holdsAccountLogs(_ logsURL: URL) -> Bool {
        let entries = (try? FileManager.default.contentsOfDirectory(
            at: logsURL, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
        )) ?? []
        return entries.contains { entry in
            AdiumLogDiscovery.serviceAccount(fromFolderName: entry.lastPathComponent) != nil
                && (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        }
    }

    private static func loadAccountPrefs(at userDirectoryURL: URL) -> [String: Any] {
        let prefsURL = userDirectoryURL.appendingPathComponent("AccountPrefs.plist")
        guard let data = try? Data(contentsOf: prefsURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else {
            return [:]
        }
        return plist
    }

    /// Returns the hostname if it looks like a valid server address, nil otherwise.
    ///
    /// Adium's "Connect Host" field sometimes contains port numbers (e.g. "5222")
    /// instead of hostnames. This validates that the string contains at least one letter
    /// or is a dotted IP address.
    private static func validHostname(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        // Reject if it looks like a bare port number (all digits)
        if value.allSatisfy(\.isNumber) { return nil }
        return value
    }
}
