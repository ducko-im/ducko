public extension String {
    /// The text on one line: each run of whitespace, line breaks included, as one space, and none at either end. Nil
    /// when only whitespace is left. A name, a reason, or another short text a room or server supplies goes through it
    /// before it is shown in a line of its own, so a line break in it cannot start what reads as another line.
    var collapsedToOneLine: String? {
        let words = split(whereSeparator: \.isWhitespace)
        return words.isEmpty ? nil : words.joined(separator: " ")
    }

    /// The text on one line: each run of line breaks as one space, and none at either end. Its other whitespace stays, as
    /// in a file name, which is typed back as it is shown.
    var joiningLines: String {
        split(whereSeparator: \.isNewline).joined(separator: " ")
    }
}
