import DuckoTestSupport
import Foundation
import Logging
import Testing
@testable import DuckoCore

struct LoggingConfigurationTests {
    @Test(arguments: [
        ("default", Logger.Level.info),
        ("debug", Logger.Level.debug),
        ("verbose", Logger.Level.trace),
        ("chatty", Logger.Level.info)
    ])
    func `log level maps the supplied store dynamically`(raw: String, expected: Logger.Level) {
        let fixture = PreferencesFixture()
        #expect(LoggingConfiguration.fileLogLevel(from: fixture.defaults) == .info)
        fixture.defaults.set(raw, forKey: LogLevelPreference.userDefaultsKey)
        #expect(LoggingConfiguration.fileLogLevel(from: fixture.defaults) == expected)
        fixture.defaults.set("verbose", forKey: LogLevelPreference.userDefaultsKey)
        #expect(LogLevelPreference.read(from: fixture.defaults) == .verbose)
        #expect(LoggingConfiguration.fileLogLevel(from: fixture.defaults) == .trace)
        fixture.defaults.removeObject(forKey: LogLevelPreference.userDefaultsKey)
        #expect(LogLevelPreference.read(from: fixture.defaults) == .standard)
        #expect(LoggingConfiguration.fileLogLevel(from: fixture.defaults) == .info)
    }

    @Test func `log preferences are isolated between stores`() {
        let first = PreferencesFixture()
        let second = PreferencesFixture()
        first.defaults.set("debug", forKey: LogLevelPreference.userDefaultsKey)
        #expect(LoggingConfiguration.fileLogLevel(from: first.defaults) == .debug)
        #expect(LoggingConfiguration.fileLogLevel(from: second.defaults) == .info)
    }
}
