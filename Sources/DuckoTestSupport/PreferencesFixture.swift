import Foundation

/// A preferences store of its own, removed again with the fixture.
///
/// The store is a file in a temporary folder. A named suite would leave an empty property list in
/// `~/Library/Preferences` for good: the preferences daemon writes it seconds after the suite is removed, even when the
/// file was deleted in between. A deleted folder stays gone unless something writes to `defaults` afterwards, so keep
/// the fixture alive for as long as the code under test can write.
public final class PreferencesFixture {
    private let directory: URL
    public let defaults: UserDefaults

    public init() {
        do {
            self.directory = try makeTemporaryDirectory()
        } catch {
            fatalError("Couldn't create a folder for test preferences: \(error)")
        }
        self.defaults = UserDefaults(suiteName: directory.appending(path: "Preferences").path)!
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }
}
