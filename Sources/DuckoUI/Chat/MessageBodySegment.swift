import DuckoCore
import Foundation

extension ChatMessage {
    /// The styled body in the pieces it is drawn in, or nil for a message without styling.
    var styledBodySegments: [MessageBodySegment]? {
        htmlBody.flatMap(MessageBodySegment.segments(ofHTML:))
    }

    /// The body as the bubble draws it, or nil when it draws none.
    var shownBody: ShownMessageBody? {
        guard !isRetracted, !isUndecryptable, !body.isEmpty, !bodyIsAttachmentLink else { return nil }
        if body.hasPrefix("/me ") {
            return .action(String(body.dropFirst(4)))
        }
        if let segments = styledBodySegments {
            return .styled(segments)
        }
        return .plain(MessageLinks.linked(body))
    }
}

enum ShownMessageBody {
    /// A `/me` message's action, drawn after its sender's name.
    case action(String)
    case styled([MessageBodySegment])
    case plain(AttributedString)

    var containsCodeBlock: Bool {
        switch self {
        case .action, .plain: false
        case let .styled(segments): segments.contains(where: \.containsCodeBlock)
        }
    }

    var containsLink: Bool {
        switch self {
        case let .action(text): MessageLinks.linked(text).containsLink
        case let .styled(segments): segments.contains(where: \.containsLink)
        case let .plain(text): text.containsLink
        }
    }

    /// The body without its link to `previewedURL`, as `MessageLinks.hidingLink` leaves it out, or nil when nothing else
    /// is in it. An action, and a body with code blocks or quotes, keeps its link.
    func hidingLink(to previewedURL: String) -> ShownMessageBody? {
        switch self {
        case .action:
            return self
        case let .styled(segments):
            guard segments.count == 1, case let .text(text) = segments[0] else { return self }
            let rest = MessageLinks.hidingLink(to: previewedURL, in: text)
            return rest.characters.isEmpty ? nil : .styled([.text(rest)])
        case let .plain(text):
            let rest = MessageLinks.hidingLink(to: previewedURL, in: text)
            return rest.characters.isEmpty ? nil : .plain(rest)
        }
    }
}

extension ShownMessageBody {
    /// The body with its last two words kept on one line, for measuring where the last line ends. A body of several
    /// segments, whose last line nothing sits beside, stays as it is.
    var joiningLastWords: ShownMessageBody {
        switch self {
        case let .action(text):
            return .action(String(AttributedString(text).joiningLastWords.characters))
        case let .styled(segments):
            guard segments.count == 1, case let .text(text) = segments[0] else { return self }
            return .styled([.text(text.joiningLastWords)])
        case let .plain(text):
            return .plain(text.joiningLastWords)
        }
    }
}

extension AttributedString {
    /// The text with a no-break space between its last two words. In a paragraph of two lines, the system avoids leaving
    /// the last word on a line of its own. With other text after that word it does leave it there, so a text measured
    /// with something appended breaks its lines as the text alone does only when these two stay together. In a longer
    /// paragraph the system can leave the last word alone, and the joined text then takes a line more than it needs.
    var joiningLastWords: AttributedString {
        guard let lastWord = characters.lastIndex(where: { !$0.isWhitespace }),
              let space = characters[..<lastWord].lastIndex(where: \.isWhitespace), !characters[space].isNewline else { return self }
        var joined = self
        joined.characters.replaceSubrange(space ..< characters.index(after: space), with: CollectionOfOne("\u{00A0}"))
        return joined
    }
}

extension AttributedStringProtocol {
    var containsLink: Bool {
        runs.contains { $0.link != nil }
    }
}

/// Code blocks and quotes are drawn apart from the text around them.
enum MessageBodySegment {
    case text(AttributedString)
    case codeBlock(String)
    case quote([MessageBodySegment])

    private nonisolated(unsafe) static let memo = StringMemo<[MessageBodySegment]?>()

    /// A message's quotes past this many stay text, so a body of thousands of quotes, nested or side by side, neither
    /// exhausts the stack nor takes seconds to import.
    static let maxQuotes = 32

    var containsCodeBlock: Bool {
        switch self {
        case .text: false
        case .codeBlock: true
        case let .quote(segments): segments.contains(where: \.containsCodeBlock)
        }
    }

    var containsLink: Bool {
        switch self {
        case let .text(text): text.containsLink
        case .codeBlock: false
        case let .quote(segments): segments.contains(where: \.containsLink)
        }
    }

    static func segments(ofHTML html: String) -> [MessageBodySegment]? {
        memo.value(for: html) { html in
            var quotesLeft = maxQuotes
            return segments(ofHTML: html, quotesLeft: &quotesLeft)
        }
    }

    /// HTML import keeps a quote only as an indent, which `Text` does not draw, so quotes are split out of the HTML
    /// before it is imported.
    private static func segments(ofHTML html: String, quotesLeft: inout Int) -> [MessageBodySegment]? {
        var segments: [MessageBodySegment] = []
        let parts = BlockquoteSplitter.parts(of: html, splittingAtMost: quotesLeft)
        quotesLeft -= parts.count(where: \.isQuote)
        for part in parts {
            switch part {
            case let .html(fragment):
                // Whitespace between quotes imports to nothing, at the cost of an import.
                guard !fragment.allSatisfy(\.isWhitespace) else { continue }
                guard let body = HTMLAttributedStringParser.parse(fragment) else { return nil }
                segments += self.segments(of: MessageLinks.linking(body))
            case let .quote(inner):
                guard let quoted = self.segments(ofHTML: inner, quotesLeft: &quotesLeft) else { return nil }
                if !quoted.isEmpty {
                    segments.append(.quote(quoted))
                }
            }
        }
        return segments
    }

    /// Splits `body` at its code blocks: code that fills whole lines. Code within a line of text stays in the text.
    static func segments(of body: AttributedString) -> [MessageBodySegment] {
        var segments: [MessageBodySegment] = []
        var textStart = body.startIndex
        for range in codeRanges(in: body) {
            let codeRange = wholeLines(of: range, in: body)
            guard !codeRange.isEmpty else { continue }
            appendText(textStart ..< codeRange.lowerBound, of: body, to: &segments)
            segments.append(.codeBlock(String(body.characters[codeRange])))
            textStart = codeRange.upperBound
        }
        appendText(textStart ..< body.endIndex, of: body, to: &segments)
        return segments
    }

    /// The ranges of code in `body`, with runs that only differ in other attributes joined.
    static func codeRanges(in body: AttributedString) -> [Range<AttributedString.Index>] {
        var ranges: [Range<AttributedString.Index>] = []
        for run in body.runs where run.inlinePresentationIntent?.contains(.code) == true {
            if let last = ranges.last, last.upperBound == run.range.lowerBound {
                ranges[ranges.count - 1] = last.lowerBound ..< run.range.upperBound
            } else {
                ranges.append(run.range)
            }
        }
        return ranges
    }

    private static func appendText(_ range: Range<AttributedString.Index>, of body: AttributedString, to segments: inout [MessageBodySegment]) {
        let textRange = trimmingNewlines(range, in: body)
        guard !textRange.isEmpty else { return }
        segments.append(.text(AttributedString(body[textRange])))
    }

    /// The part of a code range that covers whole lines. Code that ends the line before a block, or starts the
    /// line after it, arrives joined to the block and stays with its own line's text.
    private static func wholeLines(of range: Range<AttributedString.Index>, in body: AttributedString) -> Range<AttributedString.Index> {
        let characters = body.characters
        var lowerBound = range.lowerBound
        var upperBound = range.upperBound
        if lowerBound != characters.startIndex, !characters[characters.index(before: lowerBound)].isNewline {
            lowerBound = characters[range].firstIndex(where: \.isNewline) ?? upperBound
        }
        if upperBound != characters.endIndex, !characters[upperBound].isNewline {
            upperBound = characters[lowerBound ..< upperBound].lastIndex(where: \.isNewline) ?? lowerBound
        }
        return trimmingNewlines(lowerBound ..< upperBound, in: body)
    }

    /// The line breaks at a segment's edges only separate it from its neighbors, which the layout does already.
    private static func trimmingNewlines(_ range: Range<AttributedString.Index>, in body: AttributedString) -> Range<AttributedString.Index> {
        let characters = body.characters
        var lowerBound = range.lowerBound
        var upperBound = range.upperBound
        while lowerBound < upperBound, characters[lowerBound].isNewline {
            lowerBound = characters.index(after: lowerBound)
        }
        while lowerBound < upperBound, characters[characters.index(before: upperBound)].isNewline {
            upperBound = characters.index(before: upperBound)
        }
        return lowerBound ..< upperBound
    }
}
