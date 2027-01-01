/// Text that may be secret or private, such as a password or a message's text. Its printed form never shows it, and
/// neither does that of a type holding it.
public struct RedactedText: Sendable, Hashable {
    public let text: String

    public init(_ text: String) {
        self.text = text
    }
}

extension RedactedText: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String {
        "<redacted>"
    }

    public var debugDescription: String {
        description
    }

    /// Empty, since `dump` and a failed test expectation print a value's children.
    public var customMirror: Mirror {
        Mirror(self, children: [])
    }
}
