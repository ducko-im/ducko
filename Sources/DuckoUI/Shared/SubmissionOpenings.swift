/// A task form's submission in progress, tied to the opening of the window or sheet that began it. A `Window` scene
/// keeps its state when closed, and a submission's task outlives the window. So an answer that arrives after its window
/// closed must leave a later opening alone: it never dismisses that opening, shows it the old error, or ends its
/// submission. The form calls `close()` in `onDisappear` and sends such an answer's error somewhere still in view.
struct SubmissionOpenings {
    /// One submission, tied to the opening that began it.
    struct Token {
        fileprivate let opening: Int
    }

    private var opening = 0
    /// Whether the current opening has a submission in progress.
    private(set) var isInProgress = false

    /// Starts a submission in the current opening. Call it only while no submission is in progress: the form checks
    /// `isInProgress` before it validates its fields, so a press during a submission changes no message.
    mutating func begin() -> Token {
        isInProgress = true
        return Token(opening: opening)
    }

    /// Whether the form is still in the opening that began `token`'s submission.
    func isCurrent(_ token: Token) -> Bool {
        token.opening == opening
    }

    /// Ends `token`'s submission. A later opening's submission stays in progress.
    mutating func finish(_ token: Token) {
        if isCurrent(token) { isInProgress = false }
    }

    /// Closes the form, so the next opening starts with no submission in progress.
    mutating func close() {
        opening += 1
        isInProgress = false
    }
}
