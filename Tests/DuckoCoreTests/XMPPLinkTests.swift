import Foundation
import Testing
@testable import DuckoCore

struct XMPPLinkTests {
    // MARK: - Address

    @Test(arguments: [
        ("xmpp:bob@example.com", "bob@example.com"),
        ("XmPp:Bob@Example.COM", "bob@example.com"),
        ("xmpp:bob@example.com/phone", "bob@example.com"),
        ("xmpp:bob@example.com/a@b/c?join", "bob@example.com"),
        ("xmpp:bob@example.com#top?join", "bob@example.com"),
        ("xmpp:///bob@example.com", "bob@example.com"),
        ("xmpp://me@example.org/bob@example.com/phone", "bob@example.com"),
        ("xmpp:b%6Fb@ex%61mple.com", "bob@example.com"),
        ("xmpp:jos\u{E9}@example.com", "jos\u{E9}@example.com"),
        ("xmpp:jos%C3%A9@example.com", "jos\u{E9}@example.com"),
        ("xmpp:jose\u{301}@example.com", "jos\u{E9}@example.com"),
        ("xmpp:bob@%5B::1%5D", "bob@[::1]")
    ] as [(String, String)])
    func `a link names the normalized bare address of a person or room`(_ text: String, _ address: String) throws {
        let link = try #require(XMPPLink(text))

        #expect(link.address == address)
    }

    @Test(arguments: [
        "",
        "xmpp:",
        "bob@example.com",
        "https://example.com/bob@example.com",
        " xmpp:bob@example.com",
        "xmpp:example.com",
        "xmpp:@example.com",
        "xmpp:bob@",
        "xmpp:?join",
        "xmpp:#bob@example.com",
        "xmpp://bob@example.com",
        "xmpp://bob@example.com?join",
        "xmpp:bob%40example.com",
        "xmpp:bob%40work@example.com",
        "xmpp:bob@example.com%40example.org",
        "xmpp:bob@example.com@example.org",
        "xmpp:bob%2Fphone@example.com",
        "xmpp:bob@example.com%2Fphone",
        "xmpp:bob@%5B::1%2525en0%5D%2Fnick%5D",
        "xmpp:bob%00@example.com",
        "xmpp:bob@127.0.0.1%00x",
        "xmpp:bob%0A@example.com",
        "xmpp:bob@example.com%0D%0A",
        "xmpp:bob@example.com\n",
        "xmpp:bob%20b@example.com",
        "xmpp:bob@%5B::1%2525en%E2%80%A80%5D",
        "xmpp:bob%FF@example.com",
        "xmpp:bob@example%FF.com",
        "xmpp:bob%4@example.com"
    ])
    func `a text without a usable address is no link`(_ text: String) {
        #expect(XMPPLink(text) == nil)
    }

    // MARK: - Action

    @Test(arguments: [
        ("", .none),
        ("?", .none),
        ("?;body=Hi", .none),
        ("?message", .message(body: nil)),
        ("?message;body=Hi", .message(body: RedactedText("Hi"))),
        ("?join", .join(password: nil)),
        ("?JOIN;password=abc", .join(password: RedactedText("abc"))),
        ("?%6Aoin;pass%77ord=abc", .join(password: RedactedText("abc"))),
        ("?roster", .addContact(name: nil, group: nil)),
        ("?roster;name=Bob%20B;group=Old%20Friends", .addContact(name: "Bob B", group: "Old Friends")),
        ("?subscribe;name=Bob", .addContact(name: "Bob", group: nil)),
        ("?remove", .none),
        ("?register;preauth=abc", .none),
        ("?%FFjoin", .none),
        ("?join&password=abc", .none),
        ("?join;color=blue", .join(password: nil)),
        ("?join;Password=abc", .join(password: nil))
    ] as [(String, XMPPLink.Action)])
    func `a link asks for a known action, with the keys that action takes`(_ query: String, _ action: XMPPLink.Action) throws {
        let link = try #require(XMPPLink("xmpp:bob@example.com\(query)"))

        #expect(link.action == action)
    }

    @Test(arguments: [
        (";body=a+b&c=d", "a+b&c=d"),
        (";body=50%25%2041", "50% 41"),
        (";body=%2541", "%41"),
        (";body=a%3Bb%3Dc%23d%3Fe%26f", "a;b=c#d?e&f"),
        (";body=one%0Atwo%0D%0Athree%0Dfour", "one\ntwo\nthree\nfour"),
        (";body=what?/really", "what?/really"),
        (";body=cut#off", "cut"),
        (";body=first;body=second", "first"),
        (";body=;body=second", "second"),
        (";body;body=second", "second"),
        (";body=%FF;body=second", "second"),
        (";body=5%;body=second", "second"),
        (";%FF=x;body=second", "second"),
        (";;body=second;", "second"),
        (";body=\u{301}accent", "\u{301}accent"),
        (";body=%07;body=second", "second"),
        (";body=", nil),
        (";body=%FF", nil)
    ] as [(String, String?)])
    func `a value is split off first and then decoded once, and the first usable one counts`(_ parameters: String, _ body: String?) throws {
        let link = try #require(XMPPLink("xmpp:bob@example.com?message\(parameters)"))

        #expect(link.action == .message(body: body.map(RedactedText.init)))
    }

    @Test func `control characters other than line breaks and tabs are left out of a text, but not of a password`() throws {
        let encoded = "a%09b%1B%5D52%3Bx%07%00%7F%C2%9Bc"
        let message = try #require(XMPPLink("xmpp:bob@example.com?message;body=\(encoded)"))
        let contact = try #require(XMPPLink("xmpp:bob@example.com?roster;name=Bob%1B%5B31m;group=%07"))
        let join = try #require(XMPPLink("xmpp:bob@example.com?join;password=a%07b"))

        #expect(message.action == .message(body: RedactedText("a\tb]52;xc")))
        #expect(contact.action == .addContact(name: "Bob[31m", group: nil))
        #expect(join.action == .join(password: RedactedText("a\u{7}b")))
    }

    @Test func `a long text is cut, and a long password is not`() throws {
        let long = String(repeating: "a", count: 10001)
        let message = try #require(XMPPLink("xmpp:bob@example.com?message;body=\(long)"))
        let join = try #require(XMPPLink("xmpp:bob@example.com?join;password=\(long)"))

        #expect(message.action == .message(body: RedactedText(String(long.dropLast()))))
        #expect(join.action == .join(password: RedactedText(long)))
    }

    @Test func `a text is cut before a character that doesn't fit whole`() throws {
        let fitting = String(repeating: "a", count: 9999)
        let message = try #require(XMPPLink("xmpp:bob@example.com?message;body=\(fitting)e%CC%81z"))

        #expect(message.action == .message(body: RedactedText(fitting)))
    }

    @Test func `a contact's name and group are on one line`() throws {
        let link = try #require(XMPPLink("xmpp:bob@example.com?roster;name=%0ABob%0D%0A%20B;group=%0A"))

        #expect(link.action == .addContact(name: "Bob B", group: nil))
    }

    @Test func `a name or group of whitespace alone leaves room for a later one`() throws {
        let link = try #require(XMPPLink("xmpp:bob@example.com?roster;name=%20;name=Bob;group=%0A;group=Friends"))

        #expect(link.action == .addContact(name: "Bob", group: "Friends"))
    }

    /// Comparing or composing such a text takes time that grows with the square of its length.
    @Test(arguments: [
        "xmpp:*@example.com", "xmpp:bob*@example.com", "xmpp:bob@*.com", "xmpp:bob@example.com*", "xmpp:bob@%5B::1%25*%5D",
        "xmpp:bob@example.com/*", "xmpp:bob@example.com?*", "xmpp:bob@example.com?join;*=x",
        "xmpp:bob@example.com?join;password=*", "xmpp:bob@example.com?message;body=*", "xmpp:bob@example.com?roster;name=*"
    ])
    func `a very long run of combining marks anywhere in a link is read at once`(_ pattern: String) {
        let marks = String(repeating: "%CC%81", count: 60000) + String(repeating: "%CC%A3", count: 60000)
        let text = pattern.replacing("*", with: marks)

        let elapsed = ContinuousClock().measure { _ = XMPPLink(text) }

        #expect(elapsed < .seconds(5))
    }

    // MARK: - URL

    @Test(arguments: [
        "xmpp:bob@example.com",
        "xmpp:jos\u{E9}@example.com?message;body=caf%C3%A9%0Aa%3Bb",
        "xmpp://me@example.org/room@example.com?join;password=a%25b"
    ])
    func `a URL is read like its text`(_ text: String) throws {
        let url = try #require(URL(string: text))
        let link = try #require(XMPPLink(text))

        #expect(XMPPLink(url: url) == link)
    }

    // MARK: - Printing

    @Test(arguments: ["message;body=hunter2", "join;password=hunter2"])
    func `no printed form of a link or its action shows a message text or password`(_ query: String) throws {
        let link = try #require(XMPPLink("xmpp:bob@example.com?\(query)"))
        var dumped = ""
        dump(link, to: &dumped)

        for printed in ["\(link)", String(reflecting: link), "\(link.action)", String(reflecting: link.action), dumped] {
            #expect(printed.contains("<redacted>"))
            #expect(!printed.contains("hunter2"))
        }
    }
}
