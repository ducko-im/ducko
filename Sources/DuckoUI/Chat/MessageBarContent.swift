import CoreGraphics

/// What the bar at a message holds: buttons of their own for React and Reply where they apply, and "…" for the rest.
struct MessageBarContent: Equatable {
    enum Place: Equatable {
        /// On the side of the bubble that faces the chat. A mark that says the message failed, or may not have been sent,
        /// takes room there.
        case besideBubble(hasMark: Bool)
        /// On an image that shares its bubble with others.
        case onTile(width: CGFloat)

        /// The narrowest tile that gets a button for React and one for Reply, beside Reveal in Finder in its other corner.
        static let minTileWidth: CGFloat = 118

        fileprivate var hasRoomForButtons: Bool {
            switch self {
            case let .besideBubble(hasMark): !hasMark
            case let .onTile(width): width >= Self.minTileWidth
            }
        }
    }

    /// The actions with a button of their own, in the order they stand from the bubble on.
    let buttons: [MessageAction]
    /// The actions behind "…", which leaves out what the bar already shows.
    let more: [MessageAction]

    /// Nil without actions, since a message nothing can be done with gets no bar.
    init?(actions: [MessageAction], place: Place) {
        guard !actions.isEmpty else { return nil }
        let buttons = place.hasRoomForButtons ? [MessageAction.react, .reply].filter(actions.contains) : []
        self.buttons = buttons
        self.more = actions.filter { !buttons.contains($0) }
    }
}
