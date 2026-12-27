import Foundation

public enum BuildEnvironment {
    /// Pure helper that resolves the Application Support folder name from a profile + build flag.
    /// Internal so tests can exercise both DEBUG and release branches without exposing a stable
    /// public API; tests reach it via `@testable import DuckoCore`.
    static func computeAppSupportDirectoryName(profile: String?, isDebug: Bool) -> String {
        guard isDebug else { return "Ducko" }
        if let profile { return "Ducko-Dev-\(profile)" }
        return "Ducko-Dev"
    }

    /// Pure helper that resolves the UserDefaults suite name from a profile + build flag + optional directory.
    /// Returns `nil` for release builds (so callers fall back to `.standard`). With a `directory`, which
    /// `DUCKO_PREFERENCES_IN_PROFILE` sets to the profile's, the suite is a property list in that folder, so deleting the
    /// folder deletes the preferences too. A named suite's file in `~/Library/Preferences` outlives the suite's removal.
    static func computeUserDefaultsSuiteName(profile: String?, isDebug: Bool, directory: URL? = nil) -> String? {
        guard isDebug else { return nil }
        if let directory { return directory.appending(path: "Preferences").path }
        if let profile { return "im.ducko.dev.\(profile)" }
        return "im.ducko.dev"
    }

    /// Pure helper that resolves whether Jingle offers direct candidates from the `DUCKO_JINGLE_PROXY_ONLY` value + build
    /// flag. Only a debug build withholds them, so a local transfer has to go through the server's proxy.
    static func computeJingleOffersDirectCandidates(proxyOnly: String?, isDebug: Bool) -> Bool {
        guard isDebug else { return true }
        return proxyOnly != "1"
    }

    /// Pure helper that resolves whether calls send a tone and drawn pictures instead of the microphone and the camera from the
    /// `DUCKO_CALL_SYNTHETIC_MEDIA` value + build flag. Only a debug build does, so calls can be tested where there is no such
    /// hardware.
    static func computeUsesSyntheticCallMedia(syntheticMedia: String?, isDebug: Bool) -> Bool {
        computeUsesSyntheticCallScreen(syntheticMedia: syntheticMedia, isDebug: isDebug) || isDebug && syntheticMedia == "except-screen"
    }

    /// Pure helper that resolves whether calls also share a drawn screen, from the same value. `except-screen` leaves the system's
    /// picker and capture in, to try them in a virtual machine, which has no microphone and no camera.
    static func computeUsesSyntheticCallScreen(syntheticMedia: String?, isDebug: Bool) -> Bool {
        isDebug && syntheticMedia == "1"
    }

    #if DEBUG
        private static let profileName = ProcessInfo.processInfo.environment["DUCKO_PROFILE"]
        public static let appSupportDirectoryName = computeAppSupportDirectoryName(profile: profileName, isDebug: true)
        public static let useKeychain = ProcessInfo.processInfo.environment["DUCKO_USE_KEYCHAIN"] == "1"
        private static let preferencesDirectory = ProcessInfo.processInfo.environment["DUCKO_PREFERENCES_IN_PROFILE"] == "1" ? appSupportDirectory : nil
        public static let userDefaultsSuiteName: String? = computeUserDefaultsSuiteName(
            profile: profileName, isDebug: true, directory: preferencesDirectory
        )
        public static let jingleOffersDirectCandidates = computeJingleOffersDirectCandidates(
            proxyOnly: ProcessInfo.processInfo.environment["DUCKO_JINGLE_PROXY_ONLY"], isDebug: true
        )
        public static let usesSyntheticCallMedia = computeUsesSyntheticCallMedia(
            syntheticMedia: ProcessInfo.processInfo.environment["DUCKO_CALL_SYNTHETIC_MEDIA"], isDebug: true
        )
        public static let usesSyntheticCallScreen = computeUsesSyntheticCallScreen(
            syntheticMedia: ProcessInfo.processInfo.environment["DUCKO_CALL_SYNTHETIC_MEDIA"], isDebug: true
        )
    #else
        public static let appSupportDirectoryName = computeAppSupportDirectoryName(profile: nil, isDebug: false)
        public static let useKeychain = true
        public static let userDefaultsSuiteName: String? = computeUserDefaultsSuiteName(profile: nil, isDebug: false)
        public static let jingleOffersDirectCandidates = computeJingleOffersDirectCandidates(proxyOnly: nil, isDebug: false)
        public static let usesSyntheticCallMedia = computeUsesSyntheticCallMedia(syntheticMedia: nil, isDebug: false)
        public static let usesSyntheticCallScreen = computeUsesSyntheticCallScreen(syntheticMedia: nil, isDebug: false)
    #endif

    public static var appSupportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent(appSupportDirectoryName, isDirectory: true)
    }
}
