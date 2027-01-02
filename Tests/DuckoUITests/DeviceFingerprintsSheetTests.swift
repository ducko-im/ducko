import DuckoCore
import Foundation
import Testing
@testable import DuckoUI

struct DeviceFingerprintsSheetTests {
    private static let contactJID = "lena@ducko.test"
    private static let ownJID = "alice@ducko.test"

    // MARK: - Trust Pop-Up

    struct TrustCase {
        let level: OMEMOTrustLevel
        let trustOnFirstUse: Bool
        let choice: DeviceTrustChoice
    }

    @Test(arguments: [
        TrustCase(level: .verified, trustOnFirstUse: true, choice: .verified),
        TrustCase(level: .trusted, trustOnFirstUse: false, choice: .trusted),
        TrustCase(level: .untrusted, trustOnFirstUse: true, choice: .notTrusted),
        TrustCase(level: .undecided, trustOnFirstUse: true, choice: .undecided(isTrustedOnFirstUse: true)),
        TrustCase(level: .undecided, trustOnFirstUse: false, choice: .undecided(isTrustedOnFirstUse: false))
    ])
    func `the pop-up shows the user's decision, and a device without one as undecided`(_ trust: TrustCase) {
        #expect(DeviceTrustChoice(trust.level, trustOnFirstUse: trust.trustOnFirstUse) == trust.choice)
    }

    @Test func `an undecided device shows that and offers every decision, and a decided one offers only decisions`() {
        let undecided = DeviceTrustChoice.undecided(isTrustedOnFirstUse: true)

        #expect(DeviceTrustChoice.choices(for: .undecided, trustOnFirstUse: true) == [undecided, .verified, .trusted, .notTrusted])
        #expect(undecided.isDisabled(forFingerprint: "05ab"))
        #expect(DeviceTrustChoice.choices(for: .trusted, trustOnFirstUse: true) == [.verified, .trusted, .notTrusted])
    }

    @Test(arguments: [(DeviceTrustChoice.verified, true), (.trusted, true), (.notTrusted, false), (.resetSession, false)])
    func `a trust can't be chosen until the device's fingerprint is known`(_ choice: DeviceTrustChoice, _ needsFingerprint: Bool) {
        #expect(choice.isDisabled(forFingerprint: "") == needsFingerprint)
        #expect(!choice.isDisabled(forFingerprint: "05ab"))
    }

    // MARK: - Layout

    @Test func `a contact without listed devices hasn't set up encryption`() {
        #expect(
            DeviceFingerprintsLayout.emptyContactDevicesText(peerName: "Lena", isListed: true)
                == "Lena hasn't set up encryption yet, so your messages can't be encrypted."
        )
    }

    @Test func `devices that couldn't be listed say nothing about the contact's encryption`() {
        #expect(DeviceFingerprintsLayout.emptyContactDevicesText(peerName: "Lena", isListed: false) == "Devices can't be listed right now.")
    }

    @Test func `a chat with a contact shows This Mac, the contact's devices and your other devices, and Reset All`() {
        let layout = DeviceFingerprintsLayout(isRoom: false, peerJID: Self.contactJID, ownJID: Self.ownJID)

        #expect(layout.sections(hasThisMac: true, hasOtherOwnDevices: true) == [.thisMac, .contactDevices, .otherOwnDevices])
        #expect(layout.sections(hasThisMac: true, hasOtherOwnDevices: false) == [.thisMac, .contactDevices])
        #expect(layout.offersResetAll)
    }

    @Test func `a chat with your own address shows your devices once, with no contact section`() {
        let layout = DeviceFingerprintsLayout(isRoom: false, peerJID: Self.ownJID, ownJID: Self.ownJID)

        #expect(layout.isSelfChat)
        #expect(layout.sections(hasThisMac: true, hasOtherOwnDevices: true) == [.thisMac, .otherOwnDevices])
        #expect(layout.offersResetAll)
    }

    @Test func `a room shows your devices and offers no Reset All`() {
        let layout = DeviceFingerprintsLayout(isRoom: true, peerJID: "pond@conference.ducko.test", ownJID: Self.ownJID)

        #expect(layout.sections(hasThisMac: true, hasOtherOwnDevices: true) == [.thisMac, .otherOwnDevices])
        #expect(!layout.offersResetAll)
    }

    @Test func `while an operation runs, the pop-ups, Reset All and Done are disabled`() {
        let controls = DeviceFingerprintsLayout.controls(isBusy: true, isConnected: true, hasResettableDevice: true)

        #expect(controls == .init(isTrustPopUpDisabled: true, isResetAllDisabled: true, isDoneDisabled: true))
    }

    @Test(arguments: [(false, true), (true, false)])
    func `Reset All needs a connection and a device to reset`(_ isConnected: Bool, _ hasResettableDevice: Bool) {
        let controls = DeviceFingerprintsLayout.controls(isBusy: false, isConnected: isConnected, hasResettableDevice: hasResettableDevice)

        #expect(controls == .init(isTrustPopUpDisabled: false, isResetAllDisabled: true, isDoneDisabled: false))
    }

    @Test func `a fingerprint shows as two lines of four groups`() {
        let lines = DeviceFingerprintsLayout.fingerprintLines("05" + String(repeating: "ab", count: 32))

        #expect(lines == "abababab abababab abababab abababab\nabababab abababab abababab abababab")
    }

    // MARK: - Reset All

    private struct ResetRefused: LocalizedError {
        var errorDescription: String? {
            "The server refused the reset."
        }
    }

    @MainActor
    @Test func `Reset All resets the contact's devices, then yours`() async {
        var calls: [String] = []

        let result = await DeviceFingerprintsSheet.resetAllSessions(peerJID: Self.contactJID, ownJID: Self.ownJID, accountID: UUID()) { jid, _ in
            calls.append(jid)
            return OMEMOSessionResetReport(peerJID: jid, devices: [])
        }

        #expect(calls == [Self.contactJID, Self.ownJID])
        #expect(result.problems(peerName: "Lena").isEmpty)
    }

    @MainActor
    @Test func `Reset All resets your devices after the contact's reset failed`() async {
        var calls: [String] = []

        _ = await DeviceFingerprintsSheet.resetAllSessions(peerJID: Self.contactJID, ownJID: Self.ownJID, accountID: UUID()) { jid, _ in
            calls.append(jid)
            if jid == Self.contactJID { throw ResetRefused() }
            return OMEMOSessionResetReport(peerJID: jid, devices: [])
        }

        #expect(calls == [Self.contactJID, Self.ownJID])
    }

    @MainActor
    @Test func `Reset All in a chat with your own address resets your devices once`() async {
        var calls: [String] = []

        _ = await DeviceFingerprintsSheet.resetAllSessions(peerJID: Self.ownJID, ownJID: Self.ownJID, accountID: UUID()) { jid, _ in
            calls.append(jid)
            return OMEMOSessionResetReport(peerJID: jid, devices: [])
        }

        #expect(calls == [Self.ownJID])
    }

    /// A device marked untrusted or waiting to be trusted was reset as it should be, so it is no error.
    @MainActor
    @Test func `Reset All lists a failed half and each device whose reset failed or whose key changed or was refused`() async {
        let fine: [OMEMOSessionResetReport.Device] = [
            .init(deviceID: 1, outcome: .rebuilt(needsTrusting: false)),
            .init(deviceID: 2, outcome: .noBundle),
            .init(deviceID: 3, outcome: .notListed),
            .init(deviceID: 4, outcome: .rebuilt(needsTrusting: true)),
            .init(deviceID: 6, outcome: .discarded)
        ]
        let needingTheUser: [OMEMOSessionResetReport.Device] = [
            .init(deviceID: 5, outcome: .rebuiltKeyRefused(needsTrusting: false, newFingerprint: String(repeating: "ab", count: 32))),
            .init(deviceID: 7, outcome: .keyChanged(previousFingerprint: "", newFingerprint: String(repeating: "cd", count: 32))),
            .init(deviceID: 8, outcome: .failed("No answer"))
        ]
        let result = await DeviceFingerprintsSheet.resetAllSessions(peerJID: Self.contactJID, ownJID: Self.ownJID, accountID: UUID()) { jid, _ in
            if jid == Self.contactJID { throw ResetRefused() }
            return OMEMOSessionResetReport(peerJID: jid, devices: fine + needingTheUser)
        }

        #expect(result.problems(peerName: "Lena") == ["Lena's devices: The server refused the reset."] + needingTheUser.map(\.summary))
    }
}
