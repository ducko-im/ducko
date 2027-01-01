import DuckoCore
import Foundation
import SwiftUI

/// Opens (or selects) a chat tab in the single chat window and brings the window forward. `joinStarted` opens the chat of
/// a room once it is joined, and doesn't always bring the window forward. `calling` also calls the person.
/// Built once by the app from `ChatContainerState.open` + `openWindow(id:)` and injected
/// into the scenes that open chats, so call sites don't repeat the open-then-surface pair.
public struct OpenChatAction {
    let handler: (String, UUID?) -> Void
    private let prefills: WindowPrefills?
    private let joinedRoomHandler: JoinedRoomHandler
    private let backgroundHandler: JoinedRoomHandler
    private let callHandler: (String, UUID) -> Void

    /// Takes the room's address, the account, and a draft for the message field.
    public typealias JoinedRoomHandler = (String, UUID, RedactedText?) -> Void

    /// Without `joinedRoomHandler` and `backgroundHandler`, the chat of a room just joined opens like any other, without a
    /// draft. Without `prefills`, no link counts as opened. Without `callHandler`, a call only opens the chat.
    public init(
        prefills: WindowPrefills? = nil, handler: @escaping (String, UUID?) -> Void,
        joinedRoomHandler: JoinedRoomHandler? = nil, backgroundHandler: JoinedRoomHandler? = nil,
        callHandler: ((String, UUID) -> Void)? = nil
    ) {
        self.prefills = prefills
        self.handler = handler
        self.joinedRoomHandler = joinedRoomHandler ?? { roomJIDString, accountID, _ in handler(roomJIDString, accountID) }
        self.backgroundHandler = backgroundHandler ?? { roomJIDString, accountID, _ in handler(roomJIDString, accountID) }
        self.callHandler = callHandler ?? { handler($0, $1) }
    }

    public func callAsFunction(_ jidString: String, accountID: UUID?) {
        handler(jidString, accountID)
    }

    /// Called as a join starts. What it returns opens the room's chat once the room is joined. A join that created the
    /// room also opens its Room Settings window, and the chat window then comes up behind that one. The draft goes into the
    /// message field unsent, unless the field already holds text.
    ///
    /// Once a link was opened while the join ran, the chat only gets a tab, whether the join created the room or not: the
    /// chat window neither opens nor comes forward, and keeps its selected tab. In front of what the link opened, the chat
    /// would get the Return meant for that.
    @MainActor
    public func joinStarted() -> JoinedRoomHandler {
        let openedLinks = prefills?.openedLinks
        return { [prefills, joinedRoomHandler, backgroundHandler] roomJIDString, accountID, draft in
            let open = prefills?.openedLinks == openedLinks ? joinedRoomHandler : backgroundHandler
            open(roomJIDString, accountID, draft)
        }
    }

    /// Opens the chat with a person and calls them, so that the call's row and anything in its way are in view.
    public func calling(_ jidString: String, accountID: UUID) {
        callHandler(jidString, accountID)
    }
}

public extension EnvironmentValues {
    @Entry var openChat = OpenChatAction { _, _ in }
}
