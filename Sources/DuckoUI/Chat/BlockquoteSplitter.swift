import Foundation

/// Splits HTML at its outermost `<blockquote>` elements, leaving the HTML within each quote whole.
enum BlockquoteSplitter {
    enum Part {
        case html(String)
        case quote(String)

        var isQuote: Bool {
            switch self {
            case .html: false
            case .quote: true
            }
        }
    }

    private struct Tag {
        let range: Range<String.Index>
        let isClosing: Bool
    }

    /// Splits out at most `limit` quotes, leaving the HTML after them whole. A quote left open runs to the end. A
    /// closing tag without an opening one stays in the HTML around it.
    static func parts(of html: String, splittingAtMost limit: Int) -> [Part] {
        var parts: [Part] = []
        var htmlStart = html.startIndex
        var quoteStart = html.startIndex
        var depth = 0
        var quotes = 0
        var cursor = html.startIndex
        while let tag = nextTag(in: html, from: cursor) {
            cursor = tag.range.upperBound
            if !tag.isClosing {
                if depth == 0 {
                    guard quotes < limit else { break }
                    quotes += 1
                    parts.append(.html(String(html[htmlStart ..< tag.range.lowerBound])))
                    quoteStart = tag.range.upperBound
                }
                depth += 1
            } else if depth > 0 {
                depth -= 1
                if depth == 0 {
                    parts.append(.quote(String(html[quoteStart ..< tag.range.lowerBound])))
                    htmlStart = tag.range.upperBound
                }
            }
        }
        parts.append(depth > 0 ? .quote(String(html[quoteStart...])) : .html(String(html[htmlStart...])))
        return parts
    }

    private static func nextTag(in html: String, from start: String.Index) -> Tag? {
        var searchStart = start
        while let name = html.range(of: "blockquote", options: .caseInsensitive, range: searchStart ..< html.endIndex) {
            searchStart = name.upperBound
            guard endsTagName(at: name.upperBound, in: html),
                  let tagStart = tagStart(before: name.lowerBound, in: html, from: start) else { continue }
            // Without a `>` after this name, none follows any later one either.
            guard let end = html[name.upperBound...].firstIndex(of: ">") else { return nil }
            return Tag(range: tagStart.index ..< html.index(after: end), isClosing: tagStart.isClosing)
        }
        return nil
    }

    private static func endsTagName(at index: String.Index, in html: String) -> Bool {
        index < html.endIndex && (html[index] == ">" || html[index].isWhitespace)
    }

    /// Where the tag begins when the name at `nameStart` follows a `<` or `</`.
    private static func tagStart(
        before nameStart: String.Index, in html: String, from start: String.Index
    ) -> (index: String.Index, isClosing: Bool)? {
        guard nameStart > start else { return nil }
        let beforeName = html.index(before: nameStart)
        if html[beforeName] == "<" {
            return (beforeName, false)
        }
        guard html[beforeName] == "/", beforeName > start else { return nil }
        let beforeSlash = html.index(before: beforeName)
        return html[beforeSlash] == "<" ? (beforeSlash, true) : nil
    }
}
