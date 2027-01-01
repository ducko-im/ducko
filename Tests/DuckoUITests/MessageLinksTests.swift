import DuckoCore
import Foundation
import SwiftUI
import Testing
@testable import DuckoUI

struct MessageLinksTests {
    private func links(in text: AttributedString) -> [String] {
        text.runs.compactMap { run in
            run.link.map { "\(String(text[run.range].characters)) -> \($0.absoluteString)" }
        }
    }

    @Test
    func `A web address in a message is a link`() {
        let text = MessageLinks.linked("see https://example.com/menu for lunch")

        #expect(links(in: text) == ["https://example.com/menu -> https://example.com/menu"])
        #expect(text.runs.allSatisfy { ($0.link != nil) == ($0.swiftUI.underlineStyle != nil) })
    }

    @Test
    func `A bare domain and an email address are links`() {
        let text = MessageLinks.linked("visit example.org or write to bob@example.com")

        // The link detector gives a bare domain `http` on some macOS versions and `https` on others.
        let found = links(in: text).map { $0.replacingOccurrences(of: "-> http://", with: "-> https://") }
        #expect(found == ["example.org -> https://example.org", "bob@example.com -> mailto:bob@example.com"])
    }

    @Test(arguments: [
        "file:///Users/alice/secret.txt",
        "aesgcm://upload.example.com/photo.jpg#0123456789abcdef",
        "xmpp:example.org",
        "xmpp:?join"
    ])
    func `Any other link stays text`(body: String) {
        #expect(links(in: MessageLinks.linked("open \(body) now")).isEmpty)
    }

    @Test(arguments: [
        ("xmpp:bob@example.com", "xmpp:bob@example.com"),
        ("xmpp:room@conference.example.com?join;password=a%20b", "xmpp:room@conference.example.com?join;password=a%20b"),
        ("xmpp:j\u{FC}rgen@example.com?message;body=\u{FC}%0Aa", "xmpp:j%C3%BCrgen@example.com?message;body=%C3%BC%0Aa")
    ])
    func `An address of a person or room is a link, without the punctuation around it`(address: String, url: String) {
        #expect(links(in: MessageLinks.linked("join (\(address)), now")) == ["\(address) -> \(url)"])
        #expect(links(in: MessageLinks.linked("join \(address).")) == ["\(address) -> \(url)"])
    }

    @Test(arguments: ["https://example.com/api", "xmpp:bob@example.com"])
    func `An address in code is not a link`(address: String) {
        var code = AttributedString(address)
        code.inlinePresentationIntent = .code

        let text = MessageLinks.linking(AttributedString("call ") + code)

        #expect(links(in: text).isEmpty)
    }

    @Test
    func `A link an imported log carries stays only when it may open`() {
        var web = AttributedString("the menu")
        web.link = URL(string: "https://example.com/menu")
        var file = AttributedString(" and a file")
        file.link = URL(string: "file:///etc/hosts")

        let text = MessageLinks.linking(web + file)

        #expect(links(in: text) == ["the menu -> https://example.com/menu"])
    }

    @Test(arguments: [
        ("https://example.com", true),
        ("http://example.com", true),
        ("mailto:bob@example.com", true),
        ("file:///etc/hosts", false),
        ("xmpp:bob@example.com", true),
        ("xmpp:example.org", false),
        ("javascript:alert(1)", false)
    ] as [(String, Bool)])
    func `Only web and email addresses and links to a person or room open`(link: String, opens: Bool) throws {
        #expect(try MessageLinks.opens(#require(URL(string: link))) == opens)
    }

    /// What opening `link` tells the system, and what it hands to Ducko. `OpenURLAction.Result` can't be compared, but
    /// prints which one it is.
    private func open(_ link: String) throws -> (result: String, links: [XMPPLink]) {
        var links: [XMPPLink] = []
        let result = try MessageLinks.open(#require(URL(string: link)), OpenXMPPLinkAction { link, _ in links.append(link) })
        return (String(describing: result), links)
    }

    @Test(arguments: ["xmpp:bob@example.com?message;body=Hi", "XMPP:room@conference.example.com?join"])
    func `A link to a person or room opens in Ducko and never in the default app`(link: String) throws {
        let opened = try open(link)

        #expect(opened.result == String(describing: OpenURLAction.Result.handled))
        #expect(try opened.links == [#require(XMPPLink(link))])
    }

    @Test(arguments: [
        ("https://example.com", .systemAction),
        ("mailto:bob@example.com", .systemAction),
        ("file:///etc/hosts", .discarded),
        ("xmpp:example.org", .discarded)
    ] as [(String, OpenURLAction.Result)])
    func `A web or email address opens in the default app, and nothing else does`(link: String, expected: OpenURLAction.Result) throws {
        let opened = try open(link)

        #expect(opened.result == String(describing: expected))
        #expect(opened.links.isEmpty)
    }

    @Test(arguments: [
        ("xmpp:room@conference.example.com?join;password=a%20b", "xmpp:room@conference.example.com?join;password=a%20b"),
        ("xmpp:bob@example.com?message;body=caf\u{E9}%0Aa", "xmpp:bob@example.com?message;body=caf%C3%A9%0Aa")
    ])
    func `A formatted link to a person or room keeps its whole address`(address: String, url: String) throws {
        let text = try Self.importedText("<p>join <a href=\"\(address)\">our room</a></p>")

        #expect(links(in: text) == ["our room -> \(url)"])
    }

    @Test
    func `A formatted link to a server alone stays text`() throws {
        #expect(try !Self.importedText("<p>see <a href=\"xmpp:example.org\">our server</a></p>").containsLink)
    }

    // MARK: - Hiding a previewed link

    private static let page = "https://example.com/a"

    @Test(arguments: [
        (page, ""),
        (" \n\(page)\u{A0}", ""),
        ("example.com/a", ""),
        ("see\n\(page)", "see"),
        ("https://example.org/open?file=aesgcm://upload.example.com/a.jpg and\n\(page)", "https://example.org/open?file=aesgcm://upload.example.com/a.jpg and"),
        ("\(page)\nis nice ", "is nice"),
        ("  see \r\n\r\n \(page) \r\n", "see"),
        ("see\u{2028}\(page)", "see"),
        ("\(page)\u{A0}\n\u{1F469}\u{200D}\u{1F467} e\u{301}", "\u{1F469}\u{200D}\u{1F467} e\u{301}"),
        ("HTTPS://example.com/A%20b?q=\u{E4}\nthere", "there"),
        ("\(page)\nand https://example.org/b", "and https://example.org/b"),
        ("mail bob@example.com or see\n\(page)", "mail bob@example.com or see")
    ])
    func `a previewed link goes from a line of its own at the start or end of a text, and the rest is trimmed`(body: String, rest: String) throws {
        let text = MessageLinks.linked(body)
        let previewedLink = text.runs.compactMap(\.link).first(where: \.isPreviewable)
        let previewed = try #require(previewedLink).absoluteString

        #expect(String(MessageLinks.hidingLink(to: previewed, in: text).characters) == rest)
    }

    /// As when the first link is a picture shown in the message, which has no preview.
    @Test func `the previewed link goes when it is not the first one`() {
        let text = MessageLinks.linked("https://example.com/photo.png\n\(Self.page)")

        #expect(String(MessageLinks.hidingLink(to: Self.page, in: text).characters) == "https://example.com/photo.png")
    }

    @Test(arguments: [
        "see \(page)",
        "see: \(page)\n",
        "\(page) is nice",
        "first line\nsee \(page)",
        "\(page) is nice\nlast line",
        "see\n\(page)\nfor lunch",
        "see \(page) for lunch",
        "see \(page).",
        "(\(page))",
        "see:\(page)",
        "\(page), nice",
        "see example.com/a",
        "see\nexample.com/a",
        "example.com/a is nice",
        "https://example.org/b and \(page)",
        "no link"
    ])
    func `a link that shares its line, or is within a text, without its scheme, or after another one stays`(body: String) throws {
        let text = MessageLinks.linked(body)
        let isBare = body.contains("example.com") && !body.contains(Self.page)
        let previewed = isBare ? try #require(text.runs.compactMap(\.link).first).absoluteString : Self.page

        #expect(MessageLinks.hidingLink(to: previewed, in: text) == text)
    }

    /// An imported link's label is whatever its log says, so it may hold words the preview does not show.
    @Test(arguments: [
        "<p><a href=\"\(page)\">\(page) (moved, use the new one)</a></p>",
        "<p><a href=\"\(page)\">\(page) and read page 3</a> today</p>",
        "<p>today <a href=\"\(page)\">\(page) and read page 3</a></p>",
        "<p><a href=\"\(page)\">the menu: \(page)</a></p>",
        "<p><a href=\"\(page)\">the menu</a></p>",
        "<p><a href=\"\(page)\">example.com</a></p>",
        "<p>not <code>\(page)</code> but <a href=\"\(page)\">https://example.org/b</a></p>"
    ])
    func `an imported link whose label says anything but its address stays`(html: String) throws {
        let text = try Self.importedText(html)
        #expect(text.containsLink)

        #expect(MessageLinks.hidingLink(to: Self.page, in: text) == text)
    }

    @Test(arguments: [
        ("<p><a href=\"\(page)\">\(page)</a></p>", ""),
        ("<p><a href=\"\(page)\">\(page)</a><br>today</p>", "today"),
        ("<p>see<br><a href=\"\(page)\">\(page)</a></p>", "see")
    ])
    func `an imported link whose label is its address goes`(html: String, rest: String) throws {
        let text = try Self.importedText(html)

        #expect(String(MessageLinks.hidingLink(to: Self.page, in: text).characters) == rest)
    }

    private static func importedText(_ html: String) throws -> AttributedString {
        guard case let .styled(segments) = try #require(ShownMessageBody(html: html)), segments.count == 1, case let .text(text) = segments[0] else {
            Issue.record("Expected one styled text")
            return AttributedString()
        }
        return text
    }

    @Test
    func `a link leaves a styled text with its styling`() throws {
        let body = try #require(ShownMessageBody(html: "<p>a <strong>fine</strong> page<br>\(Self.page)</p>"))

        guard case let .styled(segments) = try #require(body.hidingLink(to: Self.page)), case let .text(rest) = try #require(segments.first) else {
            Issue.record("Expected styled text")
            return
        }
        #expect(String(rest.characters) == "a fine page")
        #expect(rest.runs.count == 3)
    }

    @Test(arguments: [
        "<p>see</p><pre><code>let x = 1</code></pre><p>\(page)</p>",
        "<blockquote>\(page)</blockquote>",
        "<blockquote>Where?</blockquote><p>\(page)</p>"
    ])
    func `a body with code blocks or quotes keeps its link`(html: String) throws {
        let body = try #require(ShownMessageBody(html: html))

        #expect(body.containsLink)
        #expect(try #require(body.hidingLink(to: Self.page)).containsLink)
    }

    @Test
    func `an action keeps its link`() throws {
        #expect(try #require(ShownMessageBody.action(Self.page).hidingLink(to: Self.page)).containsLink)
    }
}

private extension ShownMessageBody {
    init?(html: String) {
        guard let segments = MessageBodySegment.segments(ofHTML: html) else { return nil }
        self = .styled(segments)
    }
}
