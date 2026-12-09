import Foundation
import Testing
@testable import DuckoUI

struct MessageBodySegmentTests {
    private func codeSplitSegments(ofHTML html: String) throws -> [String] {
        let body = try #require(HTMLAttributedStringParser.parse(html))
        return MessageBodySegment.segments(of: body).map(described)
    }

    private func styledSegments(ofHTML html: String) throws -> [String] {
        try #require(MessageBodySegment.segments(ofHTML: html)).map(described)
    }

    private func described(_ segment: MessageBodySegment) -> String {
        switch segment {
        case let .text(text): "text: \(String(text.characters))"
        case let .codeBlock(code): "code: \(code)"
        case let .quote(segments): "quote: [\(segments.map(described).joined(separator: ", "))]"
        }
    }

    @Test
    func `A code block is split out from the text around it`() throws {
        let segments = try codeSplitSegments(ofHTML: "try this:<pre><code>let x = 1\n  print(x)</code></pre>and then run it")
        #expect(segments == ["text: try this:", "code: let x = 1\n  print(x)", "text: and then run it"])
    }

    @Test
    func `A message that is only a code block has no text around it`() throws {
        let segments = try codeSplitSegments(ofHTML: "<pre><code>only</code></pre>")
        #expect(segments == ["code: only"])
    }

    @Test
    func `Code within a line of text stays in the text`() throws {
        let segments = try codeSplitSegments(ofHTML: "run <code>swift build</code> first")
        #expect(segments == ["text: run swift build first"])
    }

    @Test
    func `Code on a line of its own is a block`() throws {
        let segments = try codeSplitSegments(ofHTML: "see:<br><code>swift build</code><br>ok")
        #expect(segments == ["text: see:", "code: swift build", "text: ok"])
    }

    @Test
    func `Inline code on the lines around a block stays with its own line`() throws {
        let segments = try codeSplitSegments(ofHTML: "run <code>x</code><pre><code>code\nmore</code></pre><code>y</code> ends it")
        #expect(segments == ["text: run x", "code: code\nmore", "text: y ends it"])
    }

    @Test
    func `Text set in a monospaced font is not code`() throws {
        let segments = try codeSplitSegments(ofHTML: #"<span style="font-family: Menlo; font-size: 12pt;">one<br>two</span>"#)
        #expect(segments == ["text: one\ntwo"])
    }

    @Test
    func `Text without code is one segment`() throws {
        let segments = try codeSplitSegments(ofHTML: "one<br>two <strong>three</strong>")
        #expect(segments == ["text: one\ntwo three"])
    }

    @Test
    func `A quote is split out from the text around it`() throws {
        let segments = try styledSegments(ofHTML: "before<blockquote>quoted<br>lines</blockquote>after")
        #expect(segments == ["text: before", "quote: [text: quoted\nlines]", "text: after"])
    }

    @Test
    func `A quote within a quote is drawn inside it`() throws {
        let segments = try styledSegments(ofHTML: "<blockquote>outer<blockquote>inner</blockquote>back out</blockquote>")
        #expect(segments == ["quote: [text: outer, quote: [text: inner], text: back out]"])
    }

    @Test
    func `A code block inside a quote stays a code block`() throws {
        let segments = try #require(MessageBodySegment.segments(ofHTML: "<blockquote>see<pre><code>x = 1</code></pre></blockquote>"))
        let containsCodeBlock = segments.contains(where: \.containsCodeBlock)
        #expect(segments.map(described) == ["quote: [text: see, code: x = 1]"])
        #expect(containsCodeBlock)
    }

    @Test
    func `A quote from an imported log is found whatever its case and attributes`() throws {
        let segments = try styledSegments(ofHTML: #"said:<BLOCKQUOTE type="cite">earlier</BLOCKQUOTE >"#)
        #expect(segments == ["text: said:", "quote: [text: earlier]"])
    }

    @Test
    func `A quote left open runs to the end`() throws {
        let segments = try styledSegments(ofHTML: "before<blockquote>quoted to the end")
        #expect(segments == ["text: before", "quote: [text: quoted to the end]"])
    }

    @Test
    func `Quotes nested deeper than the limit stay text inside the innermost quote`() throws {
        let html = String(repeating: "<blockquote>", count: 40) + "deep" + String(repeating: "</blockquote>", count: 40)
        var segments = try #require(MessageBodySegment.segments(ofHTML: html))
        var depth = 0
        while case let .quote(inner) = segments.first {
            depth += 1
            segments = inner
        }
        #expect(depth == MessageBodySegment.maxQuotes)
        #expect(segments.map(described) == ["text: deep"])
    }

    @Test
    func `Quotes past the limit stay text after the last one drawn`() throws {
        let html = String(repeating: "<blockquote>q</blockquote>", count: 40) + "after"
        let segments = try styledSegments(ofHTML: html)
        #expect(segments.dropLast() == Array(repeating: "quote: [text: q]", count: MessageBodySegment.maxQuotes))
        #expect(segments.last == "text: " + String(repeating: "q\n", count: 8) + "after")
    }
}
