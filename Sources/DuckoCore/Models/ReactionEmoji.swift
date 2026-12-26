/// What counts as an emoji in a reaction, and when two spellings of one are the same. Clients differ in whether they
/// send U+FE0F, which asks for the colored form of a character that is also plain text, as in "❤️".
public enum ReactionEmoji {
    private static let maximumScalarCount = 16
    /// How many emoji of one person count on a message, the user's own included. Other clients set no limit, so this keeps
    /// one stanza from filling a message with thousands.
    static let maximumPerPerson = 50
    private static let variationSelector: Unicode.Scalar = "\u{FE0F}"
    private static let keycapMark: Unicode.Scalar = "\u{20E3}"
    private static let joiner: Unicode.Scalar = "\u{200D}"
    private static let tags: ClosedRange<Unicode.Scalar> = "\u{E0020}" ... "\u{E007F}"
    private static let regionalIndicators: ClosedRange<Unicode.Scalar> = "\u{1F1E6}" ... "\u{1F1FF}"

    /// Whether `string` is exactly one emoji.
    public static func isEmoji(_ string: String) -> Bool {
        let scalars = string.unicodeScalars
        guard scalars.prefix(maximumScalarCount + 1).count <= maximumScalarCount, string.count == 1,
              let first = scalars.first, first.properties.isEmoji, scalars.allSatisfy(isEmojiPart)
        else { return false }
        // The only ASCII characters Unicode lists as emoji are the bases of keycaps: the digits, "#" and "*".
        if first.isASCII, !scalars.contains(keycapMark) { return false }
        let regionalIndicatorCount = scalars.count(where: regionalIndicators.contains)
        return regionalIndicatorCount == 0 || regionalIndicatorCount == 2
    }

    /// What all spellings of `emoji` share.
    public static func key(of emoji: String) -> String {
        String(String.UnicodeScalarView(emoji.unicodeScalars.filter { $0 != variationSelector }))
    }

    /// The emoji that a set `strings` someone sent counts as, up to `maximumPerPerson`.
    public static func receivedSet(_ strings: [String]) -> [String] {
        distinct(strings, atMost: maximumPerPerson)
    }

    /// Those of `strings` that are one emoji, each once whatever its spelling.
    static func distinct(_ strings: [String], atMost limit: Int = .max) -> [String] {
        var counted: [String] = []
        var seen: Set<String> = []
        for string in strings where isEmoji(string) && seen.insert(key(of: string)).inserted {
            counted.append(string)
            if counted.count == limit { break }
        }
        return counted
    }

    /// `emoji` spelled so that it draws in color: U+FE0F follows each character that is plain text by default, unless a
    /// skin tone does.
    public static func displayForm(of emoji: String) -> String {
        let scalars = Array(emoji.unicodeScalars)
        var spelled = String.UnicodeScalarView()
        for (index, scalar) in scalars.enumerated() {
            spelled.append(scalar)
            guard scalar.properties.isEmoji, !scalar.properties.isEmojiPresentation else { continue }
            let next = index + 1 < scalars.count ? scalars[index + 1] : nil
            if next != variationSelector, next?.properties.isEmojiModifier != true { spelled.append(variationSelector) }
        }
        return String(spelled)
    }

    private static func isEmojiPart(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.isEmoji || scalar == variationSelector || scalar == keycapMark || scalar == joiner || tags.contains(scalar)
    }
}
