import DuckoCore
import SwiftUI

/// An account's connection status on one line: a dot plus Connected, Connecting…, Offline, or the error.
struct AccountStatusLine: View {
    let state: AccountService.ConnectionState?

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
                .accessibilityHidden(true)
            Text(joiningLines: text)
                .singleLine()
        }
    }

    private var text: String {
        switch state {
        case .connected: "Connected"
        case .connecting: "Connecting…"
        case let .error(message): message
        case .disconnected, .none: "Offline"
        }
    }

    private var color: Color {
        switch state {
        case .connected: .green
        case .connecting: .yellow
        case .error: .red
        case .disconnected, .none: .gray
        }
    }
}
