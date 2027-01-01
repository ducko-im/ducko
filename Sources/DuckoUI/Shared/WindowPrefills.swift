import DuckoCore
import Foundation

/// What a link puts into the fields of the Add Contact and Join Room windows, whose scenes take no value. Each window
/// builds a fresh form for every prefill and clears its own as it closes, so the next opening is empty.
@MainActor @Observable
public final class WindowPrefills {
    public var contact: ContactPrefill?
    public var room: RoomPrefill?
    /// How many links have opened something, be it a chat or a window. A join that ends can tell by it whether the user
    /// has gone on to a newer link.
    public private(set) var openedLinks = 0

    public init() {}

    public func noteOpenedLink() {
        openedLinks += 1
    }
}

/// The fields Add Contact starts with.
public struct ContactPrefill: Identifiable, Sendable {
    public let id = UUID()
    public let address: String
    public let name: String?
    public let group: String?
    /// Nil preselects the first enabled account.
    public let accountID: UUID?

    public init(address: String, name: String?, group: String?, accountID: UUID?) {
        self.address = address
        self.name = name
        self.group = group
        self.accountID = accountID
    }
}

/// The fields Join Room starts with, and the text for the room's message field once it is joined.
public struct RoomPrefill: Identifiable, Sendable {
    public let id = UUID()
    public let address: String
    /// Nil fills in the account's own, as an empty form does.
    public let nickname: String?
    public let password: RedactedText?
    /// Nil preselects the first enabled account.
    public let accountID: UUID?
    public let draft: RedactedText?

    public init(address: String, nickname: String?, password: RedactedText?, accountID: UUID?, draft: RedactedText?) {
        self.address = address
        self.nickname = nickname
        self.password = password
        self.accountID = accountID
        self.draft = draft
    }
}
