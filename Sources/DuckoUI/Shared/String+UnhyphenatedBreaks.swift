import Foundation

extension String {
    /// The longest word left as it is. A longer one, such as an address, could only wrap mid-word.
    static let unhyphenatedWordLength = 20

    /// The string with a zero-width space between the characters of each word longer than `unhyphenatedWordLength`.
    /// On macOS, `Text` hyphenates a long word it has to break, and no modifier turns that off. With the spaces, it breaks
    /// the word at a character boundary without a hyphen. Only for text that cannot be selected, since the spaces would
    /// reach the pasteboard.
    var withUnhyphenatedBreaks: String {
        split(separator: " ", omittingEmptySubsequences: false).map { word in
            guard word.count > Self.unhyphenatedWordLength else { return String(word) }
            return word.map(String.init).joined(separator: "\u{200B}")
        }
        .joined(separator: " ")
    }
}
