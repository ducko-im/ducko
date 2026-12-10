import AppKit

/// Lets the chat window find the composer's text view, which the composer's editor hands it.
@MainActor
final class MessageFieldReference {
    weak var textView: ComposerTextView?
}
