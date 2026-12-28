import DuckoCore
import DuckoXMPP
import Foundation
import Testing
@testable import DuckoUI

struct RoomCaptionTests {
    @Test
    func `subject wins over participant count`() {
        let caption = RoomCaption.resolve(roomSubject: "Standup", participantCount: 5, membership: .joined, isCompact: false)
        #expect(caption == .subject("Standup"))
        #expect(caption.hasSecondLine)
    }

    @Test
    func `empty subject falls through to participant count`() {
        #expect(RoomCaption.resolve(roomSubject: "", participantCount: 3, membership: .joined, isCompact: false) == .participants(3))
        #expect(RoomCaption.resolve(roomSubject: nil, participantCount: 3, membership: .joined, isCompact: false) == .participants(3))
    }

    @Test
    func `no caption when subject empty and no participants`() {
        let caption = RoomCaption.resolve(roomSubject: nil, participantCount: 0, membership: nil, isCompact: false)
        #expect(caption == .none)
        #expect(!caption.hasSecondLine)
    }

    /// While the account is not connected, no membership is known, so the row shows its subject.
    @Test
    func `an offline room keeps the subject caption`() {
        #expect(RoomCaption.resolve(roomSubject: "Standup", participantCount: 0, membership: nil, isCompact: false) == .subject("Standup"))
    }

    static let outsideStates: [RoomMembership] = [
        .joining, .notJoined,
        .removed(RoomRemoval(kind: .kicked, actor: "mod", reason: nil)),
        .destroyed(RoomDestruction(reason: "Moved", replacement: nil)),
        .refused(RoomJoinRefusal(condition: .registrationRequired, text: nil, attemptedNickname: "alice"))
    ]

    @Test(arguments: outsideStates)
    func `a membership other than joined wins over the subject`(membership: RoomMembership) {
        let caption = RoomCaption.resolve(roomSubject: "Standup", participantCount: 5, membership: membership, isCompact: false)
        #expect(caption == .membership(membership))
        #expect(caption.hasSecondLine)
    }

    @Test(arguments: [RoomMembership.joined] + outsideStates)
    func `compact rows show no caption whatever the membership`(membership: RoomMembership) {
        let caption = RoomCaption.resolve(roomSubject: "Standup", participantCount: 5, membership: membership, isCompact: true)
        #expect(caption == .none)
        #expect(!caption.hasSecondLine)
    }
}
