import DuckoCore

/// One room in the Join Room window's list: a room of the account's room service, or one the room directory found.
struct RoomDirectoryEntry: Identifiable {
    let jidString: String
    let name: String?
    let userCount: Int?

    var id: String {
        jidString
    }

    init(_ room: DiscoveredRoom) {
        self.jidString = room.jidString
        self.name = room.name
        self.userCount = nil
    }

    init(_ channel: SearchedChannel) {
        self.jidString = channel.jidString
        self.name = channel.name
        self.userCount = channel.userCount
    }
}
