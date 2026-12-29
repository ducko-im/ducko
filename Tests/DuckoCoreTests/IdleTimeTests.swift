import Foundation
import Testing
@testable import DuckoCore

struct IdleTimeTests {
    private let since = Date(timeIntervalSince1970: 1_000_000)

    @Test(arguments: [
        (60, "1 min", "idle for 1 minute"),
        (779, "12 min", "idle for 12 minutes"),
        (10740, "2 hr", "idle for 2 hours"),
        (342_000, "3 days", "idle for 3 days")
    ])
    func `shows the largest full unit`(seconds: Int, short: String, spelledOut: String) throws {
        let time = try #require(IdleTime(since: since, now: since.addingTimeInterval(TimeInterval(seconds))))
        // The plural of a short unit, such as "hr" or "hrs", depends on the region.
        #expect(time.shortText.hasPrefix(short))
        #expect(time.spelledOutText == spelledOut)
    }

    @Test(arguments: [-30, 0, 59])
    func `has nothing to show before the first full minute`(seconds: Int) {
        #expect(IdleTime(since: since, now: since.addingTimeInterval(TimeInterval(seconds))) == nil)
    }
}
