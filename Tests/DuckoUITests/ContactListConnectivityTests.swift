import DuckoCore
import DuckoXMPP
import Foundation
import Testing
@testable import DuckoUI

struct ContactListConnectivityTests {
    private static let bound = AccountService.ConnectionState.connected(FullJID.parse("me@example.com/ducko")!)

    @Test(arguments: [
        ([bound, .connecting, .disconnected], "connected"),
        ([.connecting, .disconnected], "connecting"),
        ([.connecting, .error("refused")], "connecting"),
        ([.error("refused"), .disconnected], "offline"),
        ([.disconnected], "offline"),
        ([], "offline")
    ] as [([AccountService.ConnectionState], String)])
    func `the list reads connected over connecting over offline`(states: [AccountService.ConnectionState], expected: String) {
        let byAccount = Dictionary(uniqueKeysWithValues: states.map { (UUID(), $0) })

        #expect(ContactListConnectivity(states: byAccount).rawValue == expected)
    }
}
