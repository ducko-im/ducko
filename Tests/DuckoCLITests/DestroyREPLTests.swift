import DuckoCore
import DuckoTestSupport
import DuckoXMPP
import Foundation
import Testing
@testable import DuckoCLI

private let roomJID = "r@rooms.example.com"

/// What `/destroy` prints once the room is destroyed, and what `/rejoin` makes of such a room.
struct DestroyREPLTests {
    private struct Failure: LocalizedError {
        let errorDescription: String?
    }

    @Test(arguments: [true, false])
    func `a destroyed room prints whether its history was deleted`(includeHistory: Bool) {
        let lines = destroyedRoomLines(RoomActionOutcome(bookmarkError: nil), room: roomJID, includeHistory: includeHistory, formatter: JSONFormatter())

        #expect(lines == [JSONFormatter().formatCommandResult(.roomDestroyed(room: roomJID, historyDeleted: includeHistory))])
    }

    @Test func `history that could not be deleted is not reported as deleted, and the error prints`() throws {
        let outcome = RoomActionOutcome(bookmarkError: nil, historyError: Failure(errorDescription: "The disk is full"))

        let lines = destroyedRoomLines(outcome, room: roomJID, includeHistory: true, formatter: JSONFormatter())

        let records = try lines.map { try JSONDecoder().decode([String: String].self, from: Data($0.utf8)) }
        #expect(records.map { $0["type"] } == ["command_result", "error"])
        #expect(records.first?["history_deleted"] == "false")
        #expect(records.last?["message"] == "The disk is full")
    }

    @Test func `a bookmark error and a history error each print after the result, with the history kept too`() {
        let outcome = RoomActionOutcome(
            bookmarkError: Failure(errorDescription: "The server refused"), historyError: Failure(errorDescription: "The disk is full")
        )

        let lines = destroyedRoomLines(outcome, room: roomJID, includeHistory: false, formatter: PlainFormatter())

        #expect(lines == ["Room \(roomJID) destroyed.", "error: The server refused", "error: The disk is full"])
    }

    @Test func `a bare rejoin finds a destroyed room only while its history is kept`() {
        let rooms = REPLRooms(current: roomJID, lastLeft: nil)

        #expect(rooms.applying(.destroyed(roomJID, includeHistory: false)) == REPLRooms(current: nil, lastLeft: roomJID))
        #expect(rooms.applying(.destroyed(roomJID, includeHistory: true)) == REPLRooms(current: nil, lastLeft: nil))
    }

    @Test func `rejoining a destroyed room is refused with the reason, and another room is let through`() async throws {
        let store = MockPersistenceStore()
        let context = try await offlineREPLContext(formatter: PlainFormatter(), store: store)
        let destroyed = try #require(BareJID.parse(roomJID))
        let other = try #require(BareJID.parse("other@rooms.example.com"))
        for (room, destruction) in [(destroyed, RoomDestruction(reason: "Moved", replacement: nil)), (other, nil)] {
            await store.addConversation(Conversation(
                id: UUID(), accountID: context.accountID, jid: room, type: .groupchat, isMuted: false, unreadCount: 0,
                roomDestruction: destruction, createdAt: Date()
            ))
        }

        let error = await #expect(throws: CLIError.self) { try await requireNotDestroyed(destroyed, context: context) }
        #expect(error?.localizedDescription == "\(roomJID): Destroyed: Moved (use /join to create a new room there)")
        await #expect(throws: Never.self) { try await requireNotDestroyed(other, context: context) }
    }
}
