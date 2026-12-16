import Foundation
import Observation

/// The text of an account setting's field and the value the field last sent. A commit sends the text only when it
/// differs from the value last sent, not the stored one. So Return followed by leaving the field saves once, and typing
/// the old value back while the first save is in flight still saves it.
@MainActor @Observable
final class AccountFieldDraft {
    var text: String
    private(set) var lastCommitted: String

    init(_ stored: String) {
        self.text = stored
        self.lastCommitted = stored
    }

    var trimmedText: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The trimmed text, now marked as sent, or nil when the field last sent the same value.
    func takeCommit() -> String? {
        let value = trimmedText
        guard value != lastCommitted else { return nil }
        lastCommitted = value
        return value
    }

    /// Shows the stored value again, after a save of the field failed.
    func reset(to stored: String) {
        text = stored
        lastCommitted = stored
    }
}
