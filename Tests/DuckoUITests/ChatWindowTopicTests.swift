import DuckoTestSupport
import DuckoXMPP
import SwiftUI
import Testing
@testable import DuckoCore
@testable import DuckoUI

/// Who is offered to change a room's topic.
@MainActor
struct ChatWindowTopicTests {
    struct Case {
        let role: RoomRole
        /// The values of the room's setting for participants changing the topic, or nil when it says nothing about it.
        let setting: [String]?
        let canChange: Bool
    }

    private static func room(allowing setting: [String]?) -> FixedFeatureSource {
        var source = FixedFeatureSource(roomFeatures: [])
        source.roomForms = [[
            DataFormField(variable: "FORM_TYPE", values: ["http://jabber.org/protocol/muc#roominfo"]),
            setting.map { DataFormField(variable: "muc#roomconfig_changesubject", values: $0) }
        ].compactMap(\.self)]
        return source
    }

    @Test(arguments: [
        Case(role: .moderator, setting: ["0"], canChange: true),
        Case(role: .participant, setting: ["0"], canChange: false),
        Case(role: .participant, setting: ["false"], canChange: false),
        // As Prosody sends it.
        Case(role: .participant, setting: [], canChange: false),
        Case(role: .participant, setting: ["1"], canChange: true),
        Case(role: .participant, setting: ["true"], canChange: true),
        Case(role: .participant, setting: nil, canChange: true),
        Case(role: .visitor, setting: ["1"], canChange: false)
    ])
    func `the topic can be changed by whom the room lets, and by a participant where it does not say`(topic: Case) async throws {
        let (fixture, session) = try await ChatWindowStateTests.joinedRoomTab()
        fixture.environment.chatService.featureSource = Self.room(allowing: topic.setting)

        await session.transport.simulateReceive(
            "<presence from='room@conference.example.com/nick'><x xmlns='http://jabber.org/protocol/muc#user'>"
                + "<item affiliation='member' role='\(topic.role.rawValue)'/><status code='110'/></x></presence>"
        )
        try await eventually { fixture.windowState.myRoomRole == topic.role }

        #expect(fixture.windowState.canChangeTopic == topic.canChange)
        await fixture.environment.accountService.disconnect(accountID: fixture.accountID)
    }

    @Test func `the topic can't be changed while the account is offline`() async throws {
        let (fixture, _) = try await ChatWindowStateTests.joinedRoomTab()
        #expect(fixture.windowState.canChangeTopic)

        await fixture.environment.accountService.disconnect(accountID: fixture.accountID)

        try await eventually { !fixture.windowState.canChangeTopic }
    }

    @Test func `the pencil goes with the permission, and a topic being typed stays but can't be saved`() async throws {
        let (fixture, _) = try await ChatWindowStateTests.joinedRoomTab()
        let window = showInWindow(RoomSubjectView(windowState: fixture.windowState))
        let tree = AccessibilityTree(of: window)
        defer {
            tree.close()
            window.close()
        }
        #expect(tree.holds("room-topic-edit-button"))
        fixture.windowState.startEditingTopic()
        fixture.windowState.topicDraft = "Plans"
        try await eventually { tree.isEnabled("room-topic-save-button") == true }

        await fixture.environment.accountService.disconnect(accountID: fixture.accountID)

        try await eventually { tree.isEnabled("room-topic-save-button") == false }
        #expect(tree.holds("room-topic-field"))
        #expect(fixture.windowState.topicDraft == "Plans")
        fixture.windowState.cancelEditingTopic()
        try await eventually { tree.holds("room-topic-text") }
        #expect(!tree.holds("room-topic-edit-button"))
    }
}
