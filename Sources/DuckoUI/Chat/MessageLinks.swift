import DuckoCore
import Foundation
import SwiftUI

/// The links in a message's text. Only web and email addresses open: a link a contact sends with any other scheme, such
/// as a path on this Mac, stays plain text.
enum MessageLinks {
    private nonisolated(unsafe) static let memo = StringMemo<AttributedString>()

    static let detector: NSDataDetector = {
        do {
            return try NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        } catch {
            fatalError("Failed to create link detector: \(error)")
        }
    }()

    /// Opens only the links a message may open, whatever marked them.
    @MainActor static var openAction: OpenURLAction {
        OpenURLAction { url in
            opens(url) ? .systemAction : .discarded
        }
    }

    static func opens(_ url: URL) -> Bool {
        url.isWebAddress || url.scheme?.lowercased() == "mailto"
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
}
