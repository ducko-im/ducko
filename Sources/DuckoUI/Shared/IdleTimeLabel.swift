import DuckoCore
import SwiftUI

/// How long a contact has been idle, counting up while it shows. It is never cut off, so the text beside it gives way.
struct IdleTimeLabel: View {
    enum Style {
        /// A symbol and the short time, for rows with little room.
        case symbol
        /// After a separating dot, such as "· idle for 12 minutes".
        case spelledOut
    }

    let since: Date
    let style: Style

    var body: some View {
        TimelineView(.periodic(from: since, by: 60)) { timeline in
            if let time = IdleTime(since: since, now: timeline.date) {
                text(for: time)
                    .fixedSize()
                    .accessibilityLabel(time.spelledOutText)
            }
        }
    }

    private func text(for time: IdleTime) -> Text {
        switch style {
        case .symbol: Text("\(Image(systemName: "zzz")) \(time.shortText)")
        case .spelledOut: Text("· \(time.spelledOutText)")
        }
    }
}
