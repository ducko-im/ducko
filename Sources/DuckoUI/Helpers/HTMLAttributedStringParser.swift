import AppKit

enum HTMLAttributedStringParser {
    static func parse(_ html: String) -> AttributedString? {
        guard let data = html.data(using: .utf8), let result = try? NSMutableAttributedString(
            data: data,
            options: [.documentType: NSAttributedString.DocumentType.html, .characterEncoding: String.Encoding.utf8.rawValue],
            documentAttributes: nil
        ) else { return nil }
        let fullRange = NSRange(location: 0, length: result.length)
        // An imported message can simply be set in a monospaced font, so the trait only means code where the
        // markup marks code.
        let marksCode = html.contains("<code")
        // NSAttributedString(html:) applies per-run fonts (e.g. Helvetica 12pt from Adium logs). Keep their
        // bold, italic and monospaced traits as InlinePresentationIntent so structural formatting survives
        // while the view's inherited font takes over.
        // The fonts are read and removed on the NSAttributedString, because AttributedString's font attribute
        // requires a Sendable NSFont.
        result.enumerateAttribute(.font, in: fullRange) { value, range, _ in
            guard let font = value as? NSFont else { return }
            let traits = font.fontDescriptor.symbolicTraits
            var intents: InlinePresentationIntent = []
            if traits.contains(.bold) {
                intents.insert(.stronglyEmphasized)
            }
            if traits.contains(.italic) {
                intents.insert(.emphasized)
            }
            if marksCode, traits.contains(.monoSpace) {
                intents.insert(.code)
            }
            if !intents.isEmpty {
                result.addAttribute(.inlinePresentationIntent, value: NSNumber(value: intents.rawValue), range: range)
            }
        }
        result.removeAttribute(.font, range: fullRange)
        result.removeAttribute(.foregroundColor, range: fullRange)
        result.removeAttribute(.backgroundColor, range: fullRange)

        return AttributedString(result)
    }
}
