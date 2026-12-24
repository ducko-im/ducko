import DuckoCore
import Foundation
import Testing
@testable import DuckoCLI

struct RetractedMessageFormatterTests {
    /// A message that was corrected and then retracted, as history gives it: without its text.
    private static let message = ChatMessage(
        id: UUID(), conversationID: UUID(), fromJID: "carol@example.com", body: "", timestamp: Date(), isOutgoing: false,
        isDelivered: false, isEdited: true, type: "chat", isRetracted: true, retractedAt: Date(), isEncrypted: true
    )

    @Test(arguments: OutputFormat.allCases)
    func `a retracted message reads as retracted`(format: OutputFormat) throws {
        let output = format.makeFormatter().formatMessage(Self.message, accountJID: nil, liveSendState: nil)

        if format == .json {
            let json = try JSONDecoder().decode([String: String].self, from: Data(output.utf8))
            #expect(json["retracted"] == "true")
            #expect(json["body"]?.isEmpty == true)
        } else {
            #expect(output.contains("[retracted]"))
            #expect(output.contains("[encrypted]"))
            #expect(!output.contains("[edited]"))
        }
    }
}
