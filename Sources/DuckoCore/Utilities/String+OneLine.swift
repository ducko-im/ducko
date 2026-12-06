public extension String {
    /// The text on one line: each run of whitespace, line breaks included, as one space, and none at either end. Nil when
    /// only whitespace is left. Text a room or server supplies goes through it before it is shown in a line of its own,
    /// so a line break in it cannot start what reads as another line.
    var collapsedToOneLine: String? {
        let words = split(whereSeparator: \.isWhitespace)
        return words.isEmpty ? nil : words.joined(separator: " ")
    }
}
