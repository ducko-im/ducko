import DuckoTestSupport
import DuckoXMPP
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoUI

/// What a room holds while the user decides about the members' devices.
@MainActor
struct ChatWindowDeviceApprovalRoomTests {
    private typealias Harness = DeviceApprovalHarness

    private func heldRoom() async throws -> DeviceApprovalHarness {
        let harness = try await Harness.open([Harness.room], devices: [Harness.bob: [200], Harness.carol: [300]])
        try await harness.tab(Harness.room).submit("Hello").value
        return harness
    }

    @Test(arguments: [false, true])
    func `the first approval in a room keeps the message, which goes out with the last decision or when it is sent again`(sendsAgain: Bool) async throws {
        let harness = try await heldRoom()
        let state = try harness.tab(Harness.room)
        let approval = try #require(state.shownDeviceApproval)
        #expect(state.deviceGroups(of: approval).map(\.heading) == [Harness.bob, Harness.carol])
        #expect(approval.message(contactName: "Pond") == "Not sent yet: choose whose devices may read your messages here.")

        try await harness.decide(true, about: 200, of: Harness.bob, in: Harness.room)
        try await harness.settle()
        #expect(await harness.sent().isEmpty)
        if sendsAgain {
            await state.submit(state.trimmedDraft).value
            #expect(state.deviceApproval == nil)
        } else {
            try await harness.decide(false, about: 300, of: Harness.carol, in: Harness.room)
        }

        try await eventually { await harness.sent() == ["200"] }
        await harness.close()
    }

    @Test func `a refusal in a room can be changed in its row`() async throws {
        let harness = try await heldRoom()
        let state = try harness.tab(Harness.room)
        try await harness.decide(false, about: 200, of: Harness.bob, in: Harness.room)
        try await harness.decide(false, about: 300, of: Harness.carol, in: Harness.room)
        #expect(state.shownDeviceApproval?.message(contactName: "Pond") == "Not sent: you trust none of the members' devices.")

        try await harness.decide(true, about: 300, of: Harness.carol, in: Harness.room)

        try await eventually { await harness.sent() == ["300"] }
        await harness.close()
    }

    // MARK: - Members

    /// A member can choose any nickname.
    @Test func `a member's devices stand under the name and the address, which tells them from the user's own`() async throws {
        let harness = try await heldRoom()
        let state = try harness.tab(Harness.room)
        await harness.server.transport.simulateReceive(
            "<presence from='\(Harness.room)/Your Other Devices'><x xmlns='http://jabber.org/protocol/muc#user'>"
                + "<item affiliation='member' role='participant' jid='\(Harness.carol)/phone'/></x></presence>"
        )
        try await eventually { state.memberName(Harness.carol) == "Your Other Devices" }

        let groups = try state.deviceGroups(of: #require(state.deviceApproval))

        #expect(groups.map(\.heading) == [Harness.bob, "Your Other Devices"])
        #expect(groups.map(\.address) == [nil, Harness.carol])
        #expect(groups.map { $0.accessibilityName(of: $0.rows[0]) } == ["\(Harness.bob)'s Device 200", "Your Other Devices's Device 300, \(Harness.carol)"])
        #expect(state.roomDeviceGroup(of: Harness.alice, rows: []).address == nil)
        let window = showInWindow(DeviceApprovalBar(windowState: state))
        let content = AccessibilityTree(of: window)
        #expect(content.value(of: "device-owner-address-\(Harness.carol)") == Harness.carol)
        #expect(!content.holds("device-owner-address-\(Harness.bob)"))
        content.close()
        window.close()
        await harness.close()
    }

    @Test func `a decision about someone who is not in the room leaves a refused message held, with its rows`() async throws {
        let harness = try await Harness.open([Harness.room], devices: [Harness.bob: [200], Harness.carol: [300], "dave@example.com": [400, 401]])
        let state = try harness.tab(Harness.room)
        await harness.server.transport.blockSends { $0.contains(XMPPNamespaces.omemoBundles) }
        let submission = state.submit("Hello")
        await harness.server.transport.waitForBlockedSend()
        try await harness.trust(400, of: "dave@example.com")
        await harness.server.transport.releaseBlockedSends()
        await submission.value
        let held = try #require(state.deviceApproval)
        #expect(!held.isReady)
        try await harness.decide(false, about: 200, of: Harness.bob, in: Harness.room)
        try await harness.decide(false, about: 300, of: Harness.carol, in: Harness.room)

        try await harness.trust(401, of: "dave@example.com")
        try await harness.settle()

        #expect(state.deviceApproval?.id == held.id)
        #expect(state.deviceApproval?.rows.map(\.isApproved) == [false, false])
        #expect(state.lastSendError == nil)
        #expect(await harness.sent().isEmpty)
        await harness.close()
    }

    // MARK: - Out of the Room

    enum Departure: CaseIterable {
        case left, putOut, refused, destroyed
    }

    @Test(arguments: Departure.allCases)
    func `being out of the room for good drops what it held`(_ departure: Departure) async throws {
        let harness = try await heldRoom()
        let state = try harness.tab(Harness.room)
        let room = try #require(BareJID.parse(Harness.room))
        try await harness.rememberRoom()
        try #require(state.deviceApproval != nil)
        try await harness.settle()
        try #require(state.deviceApproval != nil)

        switch departure {
        case .left:
            try await harness.environment.chatService.leaveRoom(jid: room, accountID: harness.chat.accountID)
        case .putOut:
            await harness.server.transport.simulateReceive(
                "<presence from='\(Harness.room)/me' type='unavailable'><x xmlns='http://jabber.org/protocol/muc#user'>"
                    + "<item affiliation='none' role='none'/><status code='110'/><status code='307'/></x></presence>"
            )
        case .refused:
            try await harness.loseConnection()
            try await harness.reconnect()
            let error = XMPPStanzaError(errorType: .auth, condition: .forbidden)
            await harness.environment.chatService.handleEvent(.roomJoinRefused(room: room, nickname: "me", error: error), accountID: harness.chat.accountID)
        case .destroyed:
            await harness.environment.chatService.handleEvent(.roomDestroyed(room: room, reason: nil, alternateVenue: nil), accountID: harness.chat.accountID)
        }

        try await eventually { state.deviceApproval == nil }
        #expect(state.draftText == "Hello")
        #expect(await harness.sent().isEmpty)
        await harness.close()
    }

    /// Why the room is joined again after a reconnect.
    enum Return: CaseIterable {
        case rejoinsOnConnect
        /// Known only once the account's bookmarks are read.
        case autoJoinBookmark
    }

    @Test(arguments: Return.allCases)
    func `a room keeps what it held through a reconnect until the last decision`(_ way: Return) async throws {
        let harness = try await heldRoom()
        let state = try harness.tab(Harness.room)
        if way == .rejoinsOnConnect { try await harness.rememberRoom() }
        try await harness.loseConnection()
        try await harness.decide(true, about: 200, of: Harness.bob, in: Harness.room)
        try await harness.settle()
        #expect(state.deviceApproval?.undecidedRows.count == 1)

        try await harness.reconnect(readingBookmarks: way == .rejoinsOnConnect)
        try await harness.settle()
        #expect(state.roomMembership == .notJoined)
        #expect(state.deviceApproval?.undecidedRows.count == 1)

        try await harness.admitAgain()
        try await harness.settle()
        #expect(await harness.sent().isEmpty)
        try await harness.decide(false, about: 300, of: Harness.carol, in: Harness.room)
        try await eventually { await harness.sent() == ["200"] }
        await harness.close()
    }

    enum HeldAction: CaseIterable {
        case message, files, edit, reaction, retraction, upload
    }

    enum Absence: CaseIterable {
        case offline
        /// Connected again, with the room not joined yet, which its banner says.
        case notJoinedYet
        /// As above, with the room being joined, which no banner says.
        case joining
    }

    private func start(_ action: HeldAction, on message: ChatMessage, file: URL, in harness: DeviceApprovalHarness) async throws {
        let state = try harness.tab(Harness.room)
        switch action {
        case .message:
            await state.submit("Hello").value
        case .files:
            state.addAttachment(url: file)
            await state.submit("Hello").value
        case .edit:
            state.startEdit(of: message)
            state.editText = "Dinner?"
            await state.saveEdit()
        case .reaction:
            await state.toggleReaction("👍", on: message, acceptsUnencrypted: false)
        case .retraction:
            await state.retractMessage(message)
        case .upload:
            try await state.retryTransfer(id: harness.failedUpload(of: file, in: Harness.room))
        }
    }

    /// Why each failed upload in `state`'s chat failed.
    private func uploadFailures(in state: ChatWindowState) -> [String] {
        state.sendingTransfers.compactMap { if case let .failed(reason) = $0.state { reason } else { nil } }
    }

    @Test(arguments: HeldAction.allCases, Absence.allCases)
    func `what gets its last decision while the room can't take it fails at once, and is not sent once it can`(
        _ action: HeldAction, _ absence: Absence
    ) async throws {
        let devices: [String: [UInt32]] = [Harness.bob: [200], Harness.carol: [300]]
        try await Harness.withFiles(["a.txt"], in: Harness.room, devices: devices) { harness, web, files in
            let state = try harness.tab(Harness.room)
            try await harness.rememberRoom()
            let message = try await harness.ownMessage(in: Harness.room)
            try await start(action, on: message, file: files[0], in: harness)
            let refused = uploadFailures(in: state)
            try #require(refused.count == (action == .upload ? 1 : 0))
            try await harness.loseConnection()
            if absence != .offline { try await harness.reconnect() }
            if absence == .joining { try await harness.joinAgain() }
            try await harness.decide(true, about: 200, of: Harness.bob, in: Harness.room)
            try await harness.decide(false, about: 300, of: Harness.carol, in: Harness.room)

            try await eventually { state.deviceApproval == nil && !state.isSubmitting }
            switch action {
            case .message, .files:
                if absence != .notJoinedYet { try await eventually { state.lastSendError != nil } }
            case .edit:
                if absence != .notJoinedYet { try await eventually { state.editError != nil } }
            case .reaction, .retraction:
                try await eventually { state.lastSendError != nil }
            case .upload:
                try await eventually { uploadFailures(in: state).count == 1 && uploadFailures(in: state) != refused }
            }
            try await harness.settle()

            let notInRoom = try ChatService.ChatServiceError.notInRoom(#require(BareJID.parse(Harness.room))).localizedDescription
            switch action {
            case .message, .files:
                #expect(state.draftText == "Hello")
                #expect((state.lastSendError == nil) == (absence == .notJoinedYet))
            case .edit:
                #expect(state.editingMessage?.id == message.id)
                #expect(state.editText == "Dinner?")
                #expect((state.editError == nil) == (absence == .notJoinedYet))
                #expect((state.editError == notInRoom) == (absence == .joining))
            case .reaction, .retraction:
                break
            case .upload:
                #expect((uploadFailures(in: state) == [notInRoom]) == (absence != .offline))
            }
            // Without a connection, a file fails in its bubble, where Retry sends it again.
            #expect(uploadFailures(in: state).isEmpty == !(action == .upload || (action == .files && absence == .offline)))
            #expect(state.pendingAttachments.map(\.url) == (action == .files && absence != .offline ? files : []))

            if absence == .offline { try await harness.reconnect() }
            #expect(state.roomMembership == (absence == .joining ? .joining : .notJoined))
            try await harness.admitAgain()
            try await harness.settle()
            #expect(await harness.sent().isEmpty)
            #expect(web.requests.isEmpty)
        }
    }

    @Test func `a room that is not joined again after a reconnect drops what it held`() async throws {
        let harness = try await heldRoom()
        let state = try harness.tab(Harness.room)
        try await harness.loseConnection()
        try await harness.reconnect(readingBookmarks: false)
        try await harness.settle()
        try #require(state.deviceApproval != nil)

        try await harness.readBookmarks()

        try await eventually { state.deviceApproval == nil }
        #expect(state.draftText == "Hello")
        await harness.close()
    }
}
