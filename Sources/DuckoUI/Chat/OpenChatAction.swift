import Foundation
import SwiftUI

/// Opens (or selects) a chat tab in the single chat window and brings the window forward. `afterJoining` instead
/// leaves it behind the Room Settings of a room the join created.
/// Built once by the app from `ChatContainerState.open` + `openWindow(id:)` and injected
/// into the scenes that open chats, so call sites don't repeat the open-then-surface pair.
public struct OpenChatAction {
    let handler: (String, UUID?) -> Void
    private let joinedRoomHandler: (String, UUID) -> Void

    /// Without `joinedRoomHandler`, the chat of a room just joined opens like any other.
    public init(handler: @escaping (String, UUID?) -> Void, joinedRoomHandler: ((String, UUID) -> Void)? = nil) {
        self.handler = handler
        self.joinedRoomHandler = joinedRoomHandler ?? { handler($0, $1) }
    }

    public func callAsFunction(_ jidString: String, accountID: UUID?) {
        handler(jidString, accountID)
    }

    /// Opens the chat of a room just joined. A join that created the room also opens its Room Settings window, and the
    /// chat window then comes up behind that one.
    public func afterJoining(_ roomJIDString: String, accountID: UUID) {
        joinedRoomHandler(roomJIDString, accountID)
    }
}

public extension EnvironmentValues {
    @Entry var openChat = OpenChatAction { _, _ in }
}
