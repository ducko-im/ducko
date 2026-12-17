import DuckoCore
import Testing
@testable import DuckoCLI

/// `/omemo-trust` and `/omemo-untrust` change a stored device's trust as `omemo trust` and `omemo untrust` do.
@MainActor
struct OMEMOTrustREPLTests {
    @Test func `a device is untrusted and trusted again`() async throws {
        let context = try await OMEMODevicesREPLTests.context(formatter: PlainFormatter(), storing: [7])

        let untrusted = await omemoTrustREPLLine("bob@example.com 7", context: context, untrusting: true)
        let listedUntrusted = await omemoDevicesREPLLines("bob@example.com", context: context)
        let trusted = await omemoTrustREPLLine("bob@example.com 7", context: context, untrusting: false)
        let listedTrusted = await omemoDevicesREPLLines("bob@example.com", context: context)

        #expect(untrusted == "Untrusted device 7 for bob@example.com.")
        #expect(listedUntrusted.first?.contains("[untrusted]") == true)
        #expect(trusted == "Trusted device 7 for bob@example.com.")
        #expect(listedTrusted.first?.contains("[trusted]") == true)
    }

    @Test func `trusting an unknown device prints the error`() async throws {
        let context = try await OMEMODevicesREPLTests.context(formatter: PlainFormatter(), storing: [7])

        let line = await omemoTrustREPLLine("bob@example.com 9", context: context, untrusting: false)

        #expect(line == PlainFormatter().formatError(CLIError.omemoDeviceNotFound(deviceID: 9, jid: "bob@example.com")))
    }

    @Test(arguments: ["bob@example.com", "bob@example.com seven", "bob@example.com 7 8"])
    func `anything but an address and a device id prints the usage`(arguments: String) async throws {
        let context = try await OMEMODevicesREPLTests.context(formatter: PlainFormatter(), storing: [7])

        #expect(await omemoTrustREPLLine(arguments, context: context, untrusting: false) == PlainFormatter().formatUsageError("Usage: /omemo-trust <jid> <device-id>"))
        #expect(await omemoTrustREPLLine(arguments, context: context, untrusting: true) == PlainFormatter().formatUsageError("Usage: /omemo-untrust <jid> <device-id>"))
    }
}
