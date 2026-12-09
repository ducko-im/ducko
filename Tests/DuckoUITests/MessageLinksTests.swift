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
        "xmpp:room@conference.example.com?join"
    ])
    func `A link that is not a web or email address stays text`(body: String) {
        #expect(links(in: MessageLinks.linked("open \(body) now")).isEmpty)
    }

    @Test
    func `An address in code is not a link`() {
        var code = AttributedString("https://example.com/api")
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
        ("xmpp:bob@example.com", false),
        ("javascript:alert(1)", false)
    ] as [(String, Bool)])
    func `Only web and email addresses open`(link: String, opens: Bool) throws {
        #expect(try MessageLinks.opens(#require(URL(string: link))) == opens)
    }
}
