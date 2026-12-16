import Testing
@testable import DuckoUI

struct AccountSetupViewTests {
    @Test func `without Adium data Welcome opens on Login and offers no Import`() {
        #expect(AccountSetupView.initialMode(hasImportableData: false) == .login)
        #expect(AccountSetupView.visibleModes(hasImportableData: false) == [.login, .register])
    }

    @Test func `with Adium data Welcome opens on Import, listed first`() {
        #expect(AccountSetupView.initialMode(hasImportableData: true) == .importAdium)
        #expect(AccountSetupView.visibleModes(hasImportableData: true) == [.importAdium, .login, .register])
    }

    /// Steps through a sign-in on a server the check could not reach but whose sign-in reports the offer.
    @Test func `the browser button follows the address the offer was confirmed for`() {
        let address = "alice@ducko.test"

        // An inconclusive check confirms nothing.
        #expect(!AccountSetupView.showsBrowserSignInButton(confirmedAddress: nil, address: address, isOfferShowing: false))
        // A failed sign-in confirms the address, but its own offer shows the only browser button.
        #expect(!AccountSetupView.showsBrowserSignInButton(confirmedAddress: address, address: address, isOfferShowing: true))
        // Signing in through the browser dismisses that offer, and the button stays, also while a client ID is asked for.
        #expect(AccountSetupView.showsBrowserSignInButton(confirmedAddress: address, address: address, isOfferShowing: false))
        // Editing the address hides it.
        #expect(!AccountSetupView.showsBrowserSignInButton(confirmedAddress: address, address: "alice@ducko.tes", isOfferShowing: false))
        #expect(!AccountSetupView.showsBrowserSignInButton(confirmedAddress: nil, address: "alice@ducko.tes", isOfferShowing: false))
    }
}
