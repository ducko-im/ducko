import Foundation
import Testing
@testable import DuckoApp

struct NoticeSubjectTests {
    /// A notification can be from an earlier run, which leaves only what it was posted with.
    @Test(arguments: [NoticeSubject.message(id: UUID(), conversationID: UUID()), .fileOffer(id: "offer-1")])
    func `a notification's identifier and user info tell what it is about`(subject: NoticeSubject) {
        var userInfo = subject.userInfo
        userInfo["jid"] = "friend@example.com"

        #expect(NoticeSubject(identifier: subject.identifier, userInfo: userInfo) == subject)
        #expect(NoticeSubject(identifier: "other", userInfo: userInfo) == nil)
    }

    @Test func `reading a chat settles its notifications but for those of later messages and of other chats`() {
        let chat = UUID()
        let (read, later) = (UUID(), UUID())

        #expect(NoticeSubject.message(id: read, conversationID: chat).isRead(in: chat, later: [later]))
        #expect(!NoticeSubject.message(id: later, conversationID: chat).isRead(in: chat, later: [later]))
        #expect(!NoticeSubject.message(id: read, conversationID: UUID()).isRead(in: chat, later: [later]))
    }

    /// An offer waits for an answer on this Mac, whatever was read.
    @Test func `a file offer's notification goes with the offer, not with the chat`() {
        let offer = NoticeSubject.fileOffer(id: "1")

        #expect(!offer.isRead(in: UUID(), later: []))
        #expect(!offer.isOfferOver(waiting: ["1", "2"]))
        #expect(offer.isOfferOver(waiting: ["2"]))
        #expect(!NoticeSubject.message(id: UUID(), conversationID: UUID()).isOfferOver(waiting: []))
    }
}
