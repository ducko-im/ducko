import DuckoCore
import SwiftUI

/// A notice about the user's camera or screen, with a button to put it away where that makes sense.
struct CallNoticeView: View {
    @Environment(AppEnvironment.self) private var environment
    let notice: CallNotice
    let color: Color

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(notice.text)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier(notice.accessibilityIdentifier)

            if notice.canBeDismissed {
                Button {
                    environment.callService.dismiss(notice)
                } label: {
                    Image(systemName: "xmark")
                        .fontWeight(.semibold)
                        .padding(4)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .padding(-4)
                .tooltip("Dismiss notice")
                .accessibilityLabel("Dismiss notice")
                .accessibilityIdentifier("\(notice.accessibilityIdentifier)-dismiss")
            }
        }
        .font(.caption)
        .foregroundStyle(color)
    }
}
