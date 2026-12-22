import DuckoCore

/// How far a sent message has come, as one circle: dashed while it is being sent, outlined once the server has it, with
/// a check once it reached the contact, and filled once they read it. All four symbols are equally large, so a bubble
/// keeps its size from one to the next.
struct DeliveryIcon {
    let symbol: String
    let label: String
    let accessibilityIdentifier: String

    /// Nil for a message that may not have been sent, which is marked beside its bubble instead.
    init?(_ state: ChatMessage.SendState) {
        switch state {
        case .sending: (self.symbol, self.label, self.accessibilityIdentifier) = ("circle.dashed", "Sending", "sending-indicator")
        case .sent: (self.symbol, self.label, self.accessibilityIdentifier) = (Self.sentSymbol, "Sent", "sent-indicator")
        case .delivered: (self.symbol, self.label, self.accessibilityIdentifier) = ("checkmark.circle", "Delivered", "delivered-indicator")
        case .read: (self.symbol, self.label, self.accessibilityIdentifier) = ("checkmark.circle.fill", "Read", "read-indicator")
        case .unconfirmed: return nil
        }
    }

    /// As large as every other icon's, so it can hold a place for one.
    static let sentSymbol = "circle"
}
