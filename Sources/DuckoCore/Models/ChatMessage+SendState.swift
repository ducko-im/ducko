public extension ChatMessage {
    /// What a sent message shows about how far it has come.
    enum SendState: Sendable {
        case sending, sent, delivered, read
        /// It may not have been sent.
        case unconfirmed
    }

    /// How far this message has come, or that it may be lost. What it says for itself wins over `live`, which
    /// `ChatService.liveSendState(messageID:)` gives and which only runs ahead of its first proof. Nil for a received
    /// message, and for a sent one of which nothing is known.
    func sendState(live: ChatService.LiveSendState?) -> SendState? {
        switch (deliveryState, live) {
        case (.read, _): .read
        case (.delivered, _): .delivered
        case (.sent, _), (nil, .sent): .sent
        case (nil, .sending): .sending
        case (nil, nil): mayNotHaveBeenSent ? .unconfirmed : nil
        }
    }
}
