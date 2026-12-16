import DuckoCore
import Testing
@testable import DuckoUI

struct ProfileEditViewTests {
    @Test
    func `blank emails and phones are left out of the published profile`() {
        let profile = ProfileInfo(
            emails: [
                ProfileInfo.EmailEntry(address: "alice@example.com"),
                ProfileInfo.EmailEntry(address: " "),
                ProfileInfo.EmailEntry(address: "alice@work.example", types: [.work])
            ],
            telephones: [ProfileInfo.TelephoneEntry(number: ""), ProfileInfo.TelephoneEntry(number: "+1 555 0100")]
        )

        let published = ProfileEditView.publishable(profile)

        #expect(published.emails.map(\.address) == ["alice@example.com", "alice@work.example"])
        #expect(published.emails.last?.types == [.work])
        #expect(published.telephones.map(\.number) == ["+1 555 0100"])
    }
}
