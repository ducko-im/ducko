import DuckoCore
import DuckoTestSupport
import Foundation
import Testing

struct ChatMessageDeliveryStateTests {
    /// A message awaiting its acknowledgement that nothing has settled yet.
    private var unconfirmed: ChatMessage {
        ChatMessage(
            id: UUID(), conversationID: UUID(), fromJID: "bob@example.com", body: "hello", timestamp: Date(), isOutgoing: true,
            awaitsAcknowledgement: true, isDelivered: false, isEdited: false, type: "chat"
        )
    }

    @Test
    func `An outgoing message may be lost while it awaits its acknowledgement and nothing proves that it arrived`() {
        #expect(unconfirmed.deliveryState == nil)
        #expect(unconfirmed.mayNotHaveBeenSent)

        var untracked = unconfirmed
        untracked.awaitsAcknowledgement = false
        #expect(untracked.deliveryState == nil)
        #expect(!untracked.mayNotHaveBeenSent)
    }

    @Test
    func `A failed or retracted message is not reported as possibly lost`() {
        var failed = unconfirmed
        failed.errorText = "Blocked"
        #expect(!failed.mayNotHaveBeenSent)

        var retracted = unconfirmed
        retracted.isRetracted = true
        #expect(!retracted.mayNotHaveBeenSent)
    }

    /// A received message is stored as delivered and with its server's id, which says nothing about sending it.
    @Test
    func `A received message has no delivery state and is never possibly lost`() {
        var received = unconfirmed
        received.isOutgoing = false
        #expect(!received.mayNotHaveBeenSent)

        received.serverID = "srv"
        received.isDelivered = true
        #expect(received.deliveryState == nil)
    }

    private static let arrivalProofs: [(action: TranscriptAmendment.Action, state: ChatMessage.DeliveryState)] = [
        (.acknowledged, .sent), (.serverIDAssigned, .sent), (.delivery, .delivered), (.displayed, .read)
    ]

    @Test(arguments: arrivalProofs, [false, true])
    func `Proof that a message arrived outlasts a restart and leaves its error alone`(
        proof: (action: TranscriptAmendment.Action, state: ChatMessage.DeliveryState), failedFirst: Bool
    ) async throws {
        try await withTemporaryDirectory { directory in
            let message = unconfirmed
            func storedAfterRestart() async throws -> ChatMessage? {
                try await FileTranscriptStore(baseDirectory: directory).fetchMessages(for: message.conversationID, before: nil, limit: 10).first
            }
            try await FileTranscriptStore(baseDirectory: directory).appendMessage(message)
            #expect(try await storedAfterRestart()?.mayNotHaveBeenSent == true)

            let proven = TranscriptAmendment(action: proof.action, targetMessageID: message.id, serverID: proof.action == .serverIDAssigned ? "srv" : nil)
            let failed = TranscriptAmendment(action: .error, targetMessageID: message.id, errorText: "Blocked")
            for amendment in failedFirst ? [failed, proven] : [proven, failed] {
                try await FileTranscriptStore(baseDirectory: directory).appendAmendment(amendment, conversationID: message.conversationID)
            }

            let stored = try #require(try await storedAfterRestart())
            #expect(stored.awaitsAcknowledgement)
            #expect(stored.deliveryState == proof.state)
            #expect(stored.errorText == "Blocked")
        }
    }
}
