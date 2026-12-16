import Testing
@testable import DuckoCore

struct JIDValidationTests {
    @Test(arguments: [
        "bob@example.com",
        "room@conference.example.com",
        "Bob@Example.COM"
    ])
    func `isValidUserOrRoomJID accepts a well-formed bare JID`(_ jidString: String) {
        #expect(JIDValidation.isValidUserOrRoomJID(jidString))
    }

    @Test(arguments: [
        "",
        "@",
        "a@",
        "@b",
        "a@b@c",
        "bob@",
        "example.com",
        "bob@example.com/resource",
        "a:b@example.com",
        "bob@-bad-.com"
    ])
    func `isValidUserOrRoomJID rejects garbage, a missing localpart, an excluded character, a bad domain, a domain-only JID, and a resource part`(_ jidString: String) {
        #expect(!JIDValidation.isValidUserOrRoomJID(jidString))
    }

    @Test(arguments: [
        ("alice@x", "alice@x"),
        (" alice@x ", "alice@x"),
        ("\talice@x\n", "alice@x"),
        ("Bob@Example.COM", "bob@example.com"),
        ("room@conference.example.com", "room@conference.example.com")
    ] as [(String, String)])
    func `normalizedBareJID trims surrounding whitespace and folds case`(_ input: String, _ normalized: String) {
        #expect(JIDValidation.normalizedBareJID(input) == normalized)
    }

    @Test(arguments: ["", "   ", "a@b@c", "bob@example.com/resource", "bob@", "al ice@x"])
    func `normalizedBareJID rejects an invalid JID`(_ input: String) {
        #expect(JIDValidation.normalizedBareJID(input) == nil)
    }
}
