import Foundation

/// How long a contact has been idle, in the largest unit that is full.
public struct IdleTime: Sendable, Equatable {
    private let duration: Duration

    /// `nil` in the first minute, which has no full unit to show.
    public init?(since: Date, now: Date = Date()) {
        let seconds = now.timeIntervalSince(since)
        guard seconds >= 60 else { return nil }
        self.duration = .seconds(seconds)
    }

    /// Such as "12 min".
    public var shortText: String {
        text(width: .abbreviated)
    }

    /// Such as "idle for 12 minutes".
    public var spelledOutText: String {
        "idle for \(text(width: .wide))"
    }

    private func text(width: Duration.UnitsFormatStyle.UnitWidth) -> String {
        duration.formatted(
            .units(allowed: [.days, .hours, .minutes], width: width, maximumUnitCount: 1, fractionalPart: .hide(rounded: .down))
        )
    }
}
