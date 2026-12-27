import Foundation

/// What a notification is about. It is told by the notification's identifier and user info, so a later run of the app
/// still knows it.
enum NoticeSubject: Equatable {
    case message(id: UUID, conversationID: UUID)
    case fileOffer(id: String)

    private static let offerPrefix = "offer-"
    private static let conversationKey = "conversationID"

    var identifier: String {
        switch self {
        case let .message(id, _): Self.identifier(ofMessage: id)
        case let .fileOffer(id): Self.offerPrefix + id
        }
    }

    static func identifier(ofMessage id: UUID) -> String {
        id.uuidString
    }

    var userInfo: [String: String] {
        switch self {
        case let .message(_, conversationID): [Self.conversationKey: conversationID.uuidString]
        case .fileOffer: [:]
        }
    }

    init?(identifier: String, userInfo: [AnyHashable: Any]) {
        if identifier.hasPrefix(Self.offerPrefix) {
            self = .fileOffer(id: String(identifier.dropFirst(Self.offerPrefix.count)))
        } else if let id = UUID(uuidString: identifier),
                  let conversationID = (userInfo[Self.conversationKey] as? String).flatMap(UUID.init(uuidString:)) {
            self = .message(id: id, conversationID: conversationID)
        } else {
            return nil
        }
    }

    /// Whether this is a message of the chat `readID`, which was read up to the ones in `later`, those excluded.
    func isRead(in readID: UUID, later: Set<UUID>) -> Bool {
        guard case let .message(id, conversationID) = self else { return false }
        return conversationID == readID && !later.contains(id)
    }

    /// Whether this is a file offer that no longer waits for the user, as `waiting` holds the ids of those that do.
    func isOfferOver(waiting: Set<String>) -> Bool {
        guard case let .fileOffer(id) = self else { return false }
        return !waiting.contains(id)
    }
}
