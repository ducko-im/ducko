import Testing
@testable import DuckoUI

/// A banner's long address wraps without a hyphen, between its parts unless one of them is too long itself.
struct UnhyphenatedBreaksTests {
    @Test(arguments: ["exam", "bob@example.com", String(repeating: "a", count: 20)])
    func `a word of up to twenty characters keeps its breaks to the text`(word: String) {
        #expect(word.withUnhyphenatedBreaks == word)
    }

    @Test(arguments: [
        ("Left room@conference.example.com", ["Left room", "@conference", ".example", ".com"]),
        ("alexandra.example@chat.example.com: Refused", ["alexandra", ".example", "@chat", ".example", ".com: Refused"])
    ])
    func `a longer word, such as an address, breaks before each dot and at sign`(text: String, pieces: [String]) {
        #expect(text.withUnhyphenatedBreaks == pieces.joined(separator: "\u{200B}"))
    }

    @Test func `short words on either side of a line break stay whole`() {
        let failures = "The file is unavailable\nphotographs.png could not be saved"

        #expect(failures.withUnhyphenatedBreaks == failures)
    }

    @Test func `a part longer than twenty characters breaks between its characters`() {
        let name = String(repeating: "a", count: 21)

        #expect("\(name)@example.com".withUnhyphenatedBreaks == (name.map(String.init) + ["@example", ".com"]).joined(separator: "\u{200B}"))
    }
}
