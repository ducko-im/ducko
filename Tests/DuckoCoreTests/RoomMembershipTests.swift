import DuckoCore
import DuckoXMPP
import Testing

struct RoomMembershipTests {
    struct TextCase: Sendable, CustomTestStringConvertible {
        let membership: RoomMembership
        let text: String

        var testDescription: String {
            text
        }
    }

    @Test(arguments: [
        TextCase(membership: .joining, text: "Joining…"),
        TextCase(membership: .joined, text: "Joined"),
        TextCase(membership: .notJoined, text: "Not joined"),
        TextCase(membership: .removed(RoomRemoval(kind: .kicked, actor: "alice", reason: "spam")), text: "Removed by alice: spam"),
        TextCase(membership: .removed(RoomRemoval(kind: .kicked, actor: "alice", reason: "Spam\nerror: forged line")), text: "Removed by alice: Spam error: forged line"),
        TextCase(membership: .removed(RoomRemoval(kind: .kicked, actor: "Mod\nerror: forged line", reason: nil)), text: "Removed by Mod error: forged line"),
        TextCase(membership: .removed(RoomRemoval(kind: .banned, actor: "alice", reason: "  ")), text: "Banned by alice"),
        TextCase(membership: .removed(RoomRemoval(kind: .banned, actor: nil, reason: nil)), text: "Banned"),
        TextCase(membership: .removed(RoomRemoval(kind: .membershipRevoked, actor: "owner", reason: nil)), text: "Removed from the members by owner"),
        TextCase(membership: .destroyed(RoomDestruction(reason: nil, replacement: BareJID.parse("new@conference.example.com"))), text: "Destroyed"),
        TextCase(membership: .destroyed(RoomDestruction(reason: "Moved\nerror: forged line", replacement: nil)), text: "Destroyed: Moved error: forged line"),
        TextCase(membership: .refused(RoomJoinRefusal(condition: .forbidden, text: nil, attemptedNickname: nil)), text: "Refused: banned"),
        TextCase(membership: .refused(RoomJoinRefusal(condition: .registrationRequired, text: nil, attemptedNickname: nil)), text: "Refused: members only"),
        TextCase(membership: .refused(RoomJoinRefusal(condition: .notAuthorized, text: nil, attemptedNickname: nil)), text: "Refused: the room needs a password"),
        TextCase(membership: .refused(RoomJoinRefusal(condition: .conflict, text: nil, attemptedNickname: "alice")), text: "Refused: the nickname is taken"),
        TextCase(membership: .refused(RoomJoinRefusal(condition: .jidMalformed, text: nil, attemptedNickname: nil)), text: "Refused: the nickname is not allowed"),
        TextCase(membership: .refused(RoomJoinRefusal(condition: .notAcceptable, text: nil, attemptedNickname: nil)), text: "Refused: use your reserved nickname"),
        TextCase(
            membership: .refused(RoomJoinRefusal(condition: .notAllowed, text: nil, attemptedNickname: nil)),
            text: "Refused: the room does not exist, and you cannot create it"
        ),
        TextCase(membership: .refused(RoomJoinRefusal(condition: .serviceUnavailable, text: nil, attemptedNickname: nil)), text: "Refused: The service is unavailable"),
        TextCase(membership: .refused(RoomJoinRefusal(condition: .registrationRequired, text: "Ask an admin", attemptedNickname: nil)), text: "Refused: Ask an admin"),
        TextCase(membership: .refused(RoomJoinRefusal(condition: .forbidden, text: "  \n ", attemptedNickname: nil)), text: "Refused: banned"),
        TextCase(
            membership: .refused(RoomJoinRefusal(condition: .forbidden, text: "Spam\nerror: forged line", attemptedNickname: nil)),
            text: "Refused: Spam error: forged line"
        )
    ])
    func `each membership names itself`(textCase: TextCase) {
        #expect(textCase.membership.displayText == textCase.text)
    }

    @Test(arguments: [
        (XMPPStanzaError.Condition.forbidden, RoomJoinRefusal.Reason.banned),
        (.registrationRequired, .membersOnly), (.notAuthorized, .passwordRequired), (.conflict, .nicknameInUse),
        (.jidMalformed, .nicknameInvalid), (.notAcceptable, .nicknameReserved), (.notAllowed, .roomCreationRestricted),
        (.serviceUnavailable, .other(XMPPStanzaError.Condition.serviceUnavailable.displayText))
    ] as [(XMPPStanzaError.Condition, RoomJoinRefusal.Reason)])
    func `a refusal reads its reason from the stanza error's condition`(condition: XMPPStanzaError.Condition, reason: RoomJoinRefusal.Reason) {
        let refusal = RoomJoinRefusal(XMPPStanzaError(errorType: .cancel, condition: condition, text: "  "), attemptedNickname: "alice")

        #expect(refusal.reason == reason)
        #expect(refusal.text == "  ")
        #expect(refusal.attemptedNickname == "alice")
    }

    @Test(arguments: [
        (RoomMembership.notJoined, RoomRejoinOption.rejoin),
        (.joining, .none), (.joined, .none),
        (.removed(RoomRemoval(kind: .kicked, actor: nil, reason: nil)), .rejoin),
        (.removed(RoomRemoval(kind: .banned, actor: nil, reason: nil)), .none),
        (.removed(RoomRemoval(kind: .membershipRevoked, actor: nil, reason: nil)), .none),
        (.destroyed(RoomDestruction(reason: nil, replacement: BareJID.parse("new@conference.example.com"))), .none),
        (.refused(RoomJoinRefusal(condition: .registrationRequired, text: nil, attemptedNickname: nil)), .none),
        (.refused(RoomJoinRefusal(condition: .conflict, text: nil, attemptedNickname: nil)), .joinDialog),
        (.refused(RoomJoinRefusal(condition: .notAcceptable, text: nil, attemptedNickname: nil)), .joinDialog),
        (.refused(RoomJoinRefusal(condition: .notAllowed, text: nil, attemptedNickname: nil)), .rejoin),
        (.refused(RoomJoinRefusal(condition: .serviceUnavailable, text: nil, attemptedNickname: nil)), .rejoin)
    ] as [(RoomMembership, RoomRejoinOption)])
    func `each membership offers the way back in that can work`(membership: RoomMembership, option: RoomRejoinOption) {
        #expect(membership.rejoinOption == option)
    }
}
