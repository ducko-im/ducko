import DuckoCore
import Foundation
import SwiftUI

/// The links in a message's text. Only web and email addresses and `xmpp:` links to a person or room open. Any other link
/// a contact sends, such as a path on this Mac, stays plain text.
enum MessageLinks {
    private nonisolated(unsafe) static let memo = StringMemo<AttributedString>()
    private nonisolated(unsafe) static let addressMemo = StringMemo<String?>()

    static let detector: NSDataDetector = {
        do {
            return try NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        } catch {
            fatalError("Failed to create link detector: \(error)")
        }
    }()

    /// Opens only the links a message may open, whatever marked them.
    @MainActor static func openAction(_ openXMPPLink: OpenXMPPLinkAction) -> OpenURLAction {
        OpenURLAction { open($0, openXMPPLink) }
    }

    /// Hands an `xmpp:` link to `openXMPPLink` and a web or email address to the system, and drops any other link. The
    /// system would open an `xmpp:` link in the Mac's default app for such links, which can be another one.
    static func open(_ url: URL, _ openXMPPLink: OpenXMPPLinkAction) -> OpenURLAction.Result {
        if let link = XMPPLink(url: url) {
            openXMPPLink(link)
            return .handled
        }
        return opens(url) ? .systemAction : .discarded
    }

    static func opens(_ url: URL) -> Bool {
        url.isWebAddress || url.scheme?.lowercased() == "mailto" || XMPPLink(url: url) != nil
    }

    /// `string` with its links marked. Detecting them takes long enough to matter for a row that is built again and
    /// again, so the result is kept.
    static func linked(_ string: String) -> AttributedString {
        memo.value(for: string) { linking(AttributedString($0)) }
    }

    /// `text` with the links it mentions marked, outside its code. A link it already carries stays when it may open,
    /// and is removed otherwise.
    static func linking(_ text: AttributedString) -> AttributedString {
        var text = text
        for run in text.runs {
            if let link = run.link, !opens(link) {
                text[run.range].link = nil
                // HTML import underlines a link, which would leave this text looking like one.
                text[run.range].appKit.underlineStyle = nil
            }
        }
        let string = String(text.characters)
        let codeRanges = MessageBodySegment.codeRanges(in: text)
        for match in detector.matches(in: string, range: NSRange(string.startIndex..., in: string)) {
            guard let url = match.url, opens(url), let range = Range(match.range, in: text),
                  !codeRanges.contains(where: { $0.overlaps(range) }), !text[range].containsLink else { continue }
            text[range].link = url
        }
        for run in text.runs where run.link != nil {
            text[run.range].swiftUI.underlineStyle = .single
        }
        return text
    }

    /// `text` without its link to `previewedURL`, for a bubble that shows a preview of that link. It is empty when the
    /// link was all there was, and `text` itself when the link has to stay.
    ///
    /// Only the first link to that address goes, since that is the one a message is previewed by. Beside other text it has
    /// to be a spelled-out address on the first or last line, with that line to itself. Anywhere else it may be part of a
    /// sentence, which would be left hanging, and `example.com` may be a name rather than a link. An imported link also
    /// stays when its label says anything but its address.
    static func hidingLink(to previewedURL: String, in text: AttributedString) -> AttributedString {
        guard let (_, range) = text.runs[\.link].first(where: { link, _ in link?.absoluteString == previewedURL }) else { return text }
        // Compared by code point, since a link can end within a character, as before a combining accent.
        let scalars = text.unicodeScalars
        let label = String(String.UnicodeScalarView(scalars[range]))
        guard address(spelledOutBy: label) == previewedURL else { return text }
        let isFirst = scalars[..<range.lowerBound].allSatisfy(\.properties.isWhitespace)
        let isLast = scalars[range.upperBound...].allSatisfy(\.properties.isWhitespace)
        if isFirst, isLast { return AttributedString() }

        guard ["http://", "https://"].contains(where: label.lowercased().hasPrefix) else { return text }
        if isFirst, scalars[range.upperBound...].first(where: { !$0.isSpaceWithinLine })?.isLineBreak == true {
            return trimmingWhitespace(range.upperBound ..< text.endIndex, in: text)
        }
        if isLast, scalars[..<range.lowerBound].last(where: { !$0.isSpaceWithinLine })?.isLineBreak == true {
            return trimmingWhitespace(text.startIndex ..< range.lowerBound, in: text)
        }
        return text
    }

    /// The address `label` is, or nil when it is not one address and nothing else. Kept like `linked(_:)`'s result.
    private static func address(spelledOutBy label: String) -> String? {
        addressMemo.value(for: label) { label in
            let wholeLabel = NSRange(label.startIndex..., in: label)
            guard let match = detector.firstMatch(in: label, range: wholeLabel), match.range == wholeLabel else { return nil }
            return match.url?.absoluteString
        }
    }

    private static func trimmingWhitespace(_ range: Range<AttributedString.Index>, in text: AttributedString) -> AttributedString {
        let scalars = text.unicodeScalars[range]
        guard let first = scalars.firstIndex(where: { !$0.properties.isWhitespace }),
              let last = scalars.lastIndex(where: { !$0.properties.isWhitespace }) else { return AttributedString() }
        return AttributedString(text[first ..< scalars.index(after: last)])
    }
}

private extension Unicode.Scalar {
    var isLineBreak: Bool {
        Character(self).isNewline
    }

    var isSpaceWithinLine: Bool {
        properties.isWhitespace && !isLineBreak
    }
}
