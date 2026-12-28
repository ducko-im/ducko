import DuckoCore
import DuckoXMPP
import Foundation
import Testing

/// Which room joins the CLI remembers. A one-shot command's join is a visit: the app neither lists the room nor takes
/// its nickname. The interactive REPL's join is remembered, as the app's is.
@MainActor
struct RoomVisitProcessTests {
    private static let room = "room@conference.example.com"

    @Test(arguments: [false, true])
    func `a one-shot room command visits the room, and the REPL's join is remembered`(interactive: Bool) async throws {
        try await withLoopbackServer(responder: NoReplies(), profile: "room-visit") { _, profile in
            let run = if interactive {
                try await profile.run(["interactive", "--output", "plain"], input: "/join \(Self.room) visitor\nquit\n")
            } else {
                try await profile.run(["room", "send", Self.room, "hi", "--nickname", "visitor", "--output", "plain"])
            }
            #expect(run.exitCode == 0, Comment(rawValue: run.output + run.errors))

            let store = try profile.makeStore()
            let account = try #require(try await store.fetchAccounts().first)
            let conversation = try #require(try await store.fetchConversation(jid: Self.room, type: .groupchat, accountID: account.id, importSourceJID: nil))
            #expect(conversation.isListed == interactive)
            #expect(conversation.roomNickname == (interactive ? "visitor" : nil))
        }
    }

    @Test(arguments: [false, true])
    func `a bare /rejoin falls back to the room the last /leave left, unless /remove-room removed it since`(removed: Bool) async throws {
        try await withLoopbackServer(responder: NoReplies(), profile: "room-rejoin-fallback") { _, profile in
            // The join, the leave and the removal each spell the room otherwise, as the REPL accepts any spelling of an
            // address.
            let removal = removed ? "/remove-room rOOm@conference.example.com keep-history\n" : ""
            let input = "/join ROOM@conference.example.com visitor\n/leave Room@conference.example.com\n\(removal)/rejoin\nquit\n"
            let run = try await profile.run(["interactive", "--output", "plain"], input: input)
            let output = run.output + run.errors
            #expect(run.exitCode == 0, Comment(rawValue: output))
            // Each result names the room by its canonical address, whatever spelling the command used.
            #expect(output.contains("Left room@conference.example.com."), Comment(rawValue: output))
            #expect(output.contains("Removed room@conference.example.com from the list.") == removed, Comment(rawValue: output))
            #expect(output.contains("Usage: /rejoin [room]") == removed, Comment(rawValue: output))
        }
    }

    @Test func `a bare /rejoin after /destroy keep-history says that the room was destroyed`() async throws {
        try await withLoopbackServer(responder: NoReplies(), profile: "room-rejoin-destroyed") { _, profile in
            let input = "/join \(Self.room) visitor\n/destroy keep-history Moved\n/rejoin\nquit\n"
            let run = try await profile.run(["interactive", "--output", "plain"], input: input)
            let output = run.output + run.errors
            #expect(run.exitCode == 0, Comment(rawValue: output))
            #expect(output.contains("Room \(Self.room) destroyed."), Comment(rawValue: output))
            #expect(output.contains("error: \(Self.room): Destroyed: Moved (use /join to create a new room there)"), Comment(rawValue: output))
        }
    }

    @Test func `a refused /rejoin does not join the destroyed room`() async throws {
        try await withLoopbackServer(responder: NoReplies(), profile: "room-rejoin-refused") { _, profile in
            let store = try profile.makeStore()
            let account = try #require(try await store.fetchAccounts().first)
            try await store.upsertConversation(Conversation(
                id: UUID(), accountID: account.id, jid: #require(BareJID.parse(Self.room)), type: .groupchat, isMuted: false, unreadCount: 0,
                roomNickname: "visitor", roomDestruction: RoomDestruction(reason: "Moved", replacement: nil), createdAt: Date()
            ))

            let run = try await profile.run(["interactive", "--output", "plain"], input: "/rejoin \(Self.room)\nquit\n")

            #expect(run.exitCode == 0, Comment(rawValue: run.output + run.errors))
            #expect(run.output.contains("error: \(Self.room): Destroyed: Moved"), Comment(rawValue: run.output + run.errors))
            // A join would have taken the mark away.
            let conversation = try await profile.makeStore().fetchConversation(jid: Self.room, type: .groupchat, accountID: account.id, importSourceJID: nil)
            #expect(conversation?.roomDestruction?.reason == "Moved")
        }
    }
}
