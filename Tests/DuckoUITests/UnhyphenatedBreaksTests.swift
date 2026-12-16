import Testing
@testable import DuckoUI

/// A banner's long address wraps at a character boundary rather than with a hyphen.
struct UnhyphenatedBreaksTests {
    @Test(arguments: ["exam", String(repeating: "a", count: 20)])
    func `a word of up to twenty characters keeps its breaks to the text`(word: String) {
        #expect(word.withUnhyphenatedBreaks == word)
    }

    @Test func `a longer word, such as an address, breaks between its characters without a hyphen`() {
        let address = "room@conference.example.com"

        #expect("Left \(address)".withUnhyphenatedBreaks == "Left " + address.map(String.init).joined(separator: "\u{200B}"))
    }
}
