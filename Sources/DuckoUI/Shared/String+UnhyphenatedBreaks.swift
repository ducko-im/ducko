import Foundation

extension String {
    /// The longest word left as it is. A longer one, such as an address, may only fit in a line with a break inside it.
    static let unhyphenatedWordLength = 20

    /// The string with zero-width spaces in each word longer than `unhyphenatedWordLength`: before every "." and "@", where an
    /// address breaks best, and between the characters of a part that is still longer than that.
    /// On macOS, `Text` hyphenates a long word it has to break, and no modifier turns that off. At the spaces, it breaks
    /// the word without a hyphen. Only for text that cannot be selected, since the spaces would reach the pasteboard.
    var withUnhyphenatedBreaks: String {
        split(separator: "\n", omittingEmptySubsequences: false).map { line in
            line.split(separator: " ", omittingEmptySubsequences: false).map(\.wordWithBreaks).joined(separator: " ")
        }
        .joined(separator: "\n")
    }
}

private extension Substring {
    var wordWithBreaks: String {
        guard count > String.unhyphenatedWordLength else { return String(self) }
        return addressParts.map { part in
            part.count > String.unhyphenatedWordLength ? part.map(String.init).joined(separator: "\u{200B}") : String(part)
        }
        .joined(separator: "\u{200B}")
    }

    /// The word cut before each "." and "@".
    var addressParts: [Substring] {
        var parts: [Substring] = []
        var start = startIndex
        for index in indices.dropFirst() where self[index] == "." || self[index] == "@" {
            parts.append(self[start ..< index])
            start = index
        }
        return parts + [self[start...]]
    }
}
