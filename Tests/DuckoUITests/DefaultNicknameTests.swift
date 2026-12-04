import Testing
@testable import DuckoUI

struct DefaultNicknameTests {
    /// Mirrors a room sheet: every change to the field, the sheet's own fills included, reaches `noteChange`.
    private struct Sheet {
        var defaultNickname = DefaultNickname()
        var nickname = ""

        mutating func choose(localPart: String?) {
            let before = nickname
            defaultNickname.follow(localPart: localPart, nickname: &nickname)
            if nickname != before { defaultNickname.noteChange(nickname) }
        }

        mutating func type(_ text: String) {
            nickname = text
            defaultNickname.noteChange(nickname)
        }
    }

    @Test
    func `An empty field takes the chosen account's local part and follows a switch`() {
        var sheet = Sheet()

        sheet.choose(localPart: "alice")
        #expect(sheet.nickname == "alice")

        sheet.choose(localPart: "bob")
        #expect(sheet.nickname == "bob")
    }

    @Test
    func `A typed nickname stays across switches, even one equal to another account's local part`() {
        var sheet = Sheet()
        sheet.choose(localPart: "alice")

        sheet.type("bob")
        sheet.choose(localPart: "bob")
        sheet.choose(localPart: "alice")

        #expect(sheet.nickname == "bob")
    }

    @Test
    func `Typing back what the sheet filled in still keeps the nickname the user's`() {
        var sheet = Sheet()
        sheet.choose(localPart: "alice")
        sheet.choose(localPart: "bob")

        sheet.type("x")
        sheet.type("bob")
        sheet.choose(localPart: "alice")

        #expect(sheet.nickname == "bob")
    }

    @Test
    func `An account without a local part leaves the filled nickname to be replaced by the next switch`() {
        var sheet = Sheet()
        sheet.choose(localPart: "alice")

        sheet.choose(localPart: nil)
        #expect(sheet.nickname == "alice")

        sheet.choose(localPart: "bob")
        #expect(sheet.nickname == "bob")
    }

    @Test
    func `A cleared field is filled again`() {
        var sheet = Sheet()
        sheet.type("custom")
        sheet.choose(localPart: "alice")
        #expect(sheet.nickname == "custom")

        sheet.type("")
        sheet.choose(localPart: "bob")
        #expect(sheet.nickname == "bob")

        sheet.choose(localPart: "alice")
        #expect(sheet.nickname == "alice")
    }
}
