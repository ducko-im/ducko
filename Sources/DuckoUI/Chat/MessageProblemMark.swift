import DuckoCore
import SwiftUI

/// Marks a sent message beside its bubble: in red one that failed, in orange one that may not have been sent. The
/// tooltip and VoiceOver say which.
struct MessageProblemMark: View {
    private let notice: String
    private let color: Color
    private let identifier: String

    static func failed(_ errorText: String) -> Self {
        Self(notice: errorText, color: .red, identifier: "message-error-indicator")
    }

    static let unconfirmed = Self(notice: ChatMessage.unconfirmedNotice, color: .orange, identifier: "message-unconfirmed-indicator")

    var body: some View {
        Image(systemName: "exclamationmark.circle.fill")
            .foregroundStyle(color)
            .tooltip(notice)
            .accessibilityLabel(notice)
            .accessibilityIdentifier(identifier)
    }
}
