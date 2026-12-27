import SwiftUI

/// A call's status, whose running time counts up by itself, without anything around it being drawn again.
struct CallStatusText: View {
    let status: CallStatus
    /// What to say beside the running time.
    var addition: String?

    var body: some View {
        if case let .running(start) = status {
            TimelineView(.periodic(from: start, by: 1)) { context in
                Text(line(status.text(at: context.date)))
                    .monospacedDigit()
                    .singleLine()
                    .accessibilityLabel(line(status.spokenText(at: context.date)))
            }
            .accessibilityAddTraits(.updatesFrequently)
        } else {
            Text(status.text(at: .now))
                .singleLine()
        }
    }

    private func line(_ time: String) -> String {
        [time, addition].compactMap(\.self).joined(separator: " · ")
    }
}
