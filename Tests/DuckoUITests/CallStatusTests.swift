import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoUI

private let connectedAt = Date(timeIntervalSince1970: 1_800_000_010)
private let shownAt = connectedAt.addingTimeInterval(754)
private let sharingSymbol = "rectangle.inset.filled.and.person.filled"

/// A call's phase and what else is the matter with it, and what its item in the menu bar says.
struct CallCase: CustomTestStringConvertible {
    let testDescription: String
    let phase: Call.Phase
    var change: @Sendable (inout Call) -> Void = { _ in }
    /// Nil where there is no item.
    let text: String?
    var symbols = ["phone.fill"]
    var tint = CallMenuBarItem.Tint.call
}

struct CallMenuBarItemTests {
    @Test(arguments: [
        CallCase(testDescription: "placed", phase: .proposing, text: "Calling…"),
        CallCase(testDescription: "the other side rings", phase: .peerRinging, text: "Ringing…"),
        CallCase(testDescription: "rings here", phase: .ringingHere, text: nil),
        CallCase(testDescription: "accepted", phase: .ringingHere, change: { $0.isAnswering = true }, text: "Connecting…"),
        CallCase(testDescription: "placed on another device", phase: .placedElsewhere, text: nil),
        CallCase(testDescription: "undecided", phase: .undecided, text: nil),
        CallCase(testDescription: "connecting", phase: .connecting, text: "Connecting…"),
        CallCase(testDescription: "running", phase: .live, text: "12:34"),
        CallCase(testDescription: "muted", phase: .live, change: { $0.isMuted = true }, text: "12:34", symbols: ["mic.slash.fill"]),
        CallCase(
            testDescription: "speaking while muted", phase: .live, change: { $0.isMuted = true; $0.isSpeakingWhileMuted = true },
            text: "You’re muted", symbols: ["mic.slash.fill"], tint: .warning
        ),
        CallCase(testDescription: "reconnecting", phase: .live, change: { $0.isReconnecting = true }, text: "Reconnecting…", tint: .warning),
        CallCase(testDescription: "no audio", phase: .live, change: { $0.hasAudioTrouble = true }, text: "No audio", tint: .warning),
        CallCase(testDescription: "camera went off", phase: .live, change: { $0.cameraProblem = .refused(.notTaken) }, text: "No camera", tint: .warning),
        CallCase(testDescription: "choosing what to share", phase: .live, change: { $0.screen = .make(.choosing, nil) }, text: "12:34"),
        CallCase(testDescription: "sharing", phase: .live, change: { $0.screen = .make(.starting) }, text: "12:34", symbols: [sharingSymbol], tint: .sharing),
        CallCase(
            testDescription: "sharing and muted", phase: .live, change: { $0.screen = .make(.shown); $0.isMuted = true },
            text: "12:34", symbols: ["mic.slash.fill", sharingSymbol], tint: .sharing
        ),
        CallCase(
            testDescription: "sharing while reconnecting", phase: .live, change: { $0.screen = .make(.shown); $0.isReconnecting = true },
            text: "Reconnecting…", symbols: [sharingSymbol], tint: .warning
        ),
        CallCase(testDescription: "sharing ended by itself", phase: .live, change: { $0.screenProblem = .contentGone }, text: "Not sharing", tint: .warning)
    ])
    func `the menu bar item tells what the call is doing, in color and in words`(call: CallCase) throws {
        let item = try CallMenuBarItem(
            call: makeCall(call.phase) {
                $0.connectedAt = connectedAt
                call.change(&$0)
            }, name: "Lena", at: shownAt
        )

        #expect(item?.text == call.text)
        #expect(item.map(\.symbols) == call.text.map { _ in call.symbols })
        #expect(item.map(\.tint) == call.text.map { _ in call.tint })
    }

    @Test func `the item reads out whom the call is with and its length in words`() throws {
        let item = try CallMenuBarItem(call: makeCall(.live) { $0.connectedAt = connectedAt }, name: "Lena", at: shownAt)

        let length = Duration.seconds(754).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide))
        #expect(item?.accessibilityLabel == "Call with Lena, \(length)")
    }

    @Test func `the item reads out that the user is muted, whatever else it tells`() throws {
        let item = try CallMenuBarItem(
            call: makeCall(.live) {
                $0.hasAudioTrouble = true
                $0.isMuted = true
            }, name: "Lena", at: shownAt
        )

        #expect(item?.accessibilityLabel == "Call with Lena, No audio, muted")
    }

    @Test(arguments: [(CallScreenKind.display, "sharing your screen"), (.window, "sharing a window")])
    func `the item reads out what the user shares`(kind: CallScreenKind, spoken: String) throws {
        let item = try CallMenuBarItem(call: makeCall(.live) { $0.screen = .make(.shown, kind) }, name: "Lena", at: shownAt)

        #expect(item?.accessibilityLabel.hasSuffix(", \(spoken)") == true)
    }

    /// The menu bar draws a template in its own color.
    @MainActor
    @Test func `the item's image keeps its color`() throws {
        let item = try CallMenuBarItem(call: makeCall(.live), name: "Lena", at: shownAt)

        #expect(item?.image.isTemplate == false)
    }
}

struct CallStatusTests {
    /// Muting and hanging up do nothing for a call this device is not in.
    @Test(arguments: [
        (Call.Phase.proposing, true), (.peerRinging, true), (.connecting, true), (.live, true),
        (.ringingHere, false), (.quiet, false), (.placedElsewhere, false)
    ])
    func `only a call placed or answered here has controls`(phase: Call.Phase, hasControls: Bool) throws {
        #expect(try CallStatus(makeCall(phase))?.hasControls == hasControls)
    }

    @MainActor
    @Test func `the running time is read out in words, not as a time of day, and what is said beside it after it`() async throws {
        // Far enough into the hour that the test ends within it.
        let start = Date.now.addingTimeInterval(-7210)
        let window = showInWindow(CallStatusText(status: .running(since: start), addition: "Waiting").accessibilityIdentifier("call-status"))
        let content = AccessibilityTree(of: window)
        defer { content.close() }

        try await eventually { content.value(of: "call-status") != nil }
        let spoken = try #require(content.value(of: "call-status"))
        let hours = Duration.seconds(7200).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide))
        #expect(spoken.hasPrefix(hours + ","))
        #expect(spoken.hasSuffix(" · Waiting"))
    }

    /// The clock that draws the time can tick a hair before the second.
    @Test(arguments: [(-3.0, 0), (0, 0), (0.98, 1), (0.5, 0), (59.999, 60)])
    func `the running time counts whole seconds`(elapsed: TimeInterval, expected: Int) {
        #expect(CallStatus.seconds(from: connectedAt, to: connectedAt.addingTimeInterval(elapsed)) == expected)
    }
}

struct CallEndTextTests {
    private let date = Date(timeIntervalSince1970: 1_800_000_000)
    private var time: String { date.formatted(date: .omitted, time: .shortened) }

    @Test func `a call tells how it went and then when, and a missed one when it came first`() {
        let shown = { (record: CallRecord) in
            CallEndText(record: record, date: date).shown
        }

        #expect(shown(CallRecord(callID: "c", outcome: .answered, length: 754, problem: .connectionLost)) == "12:34 · Connection lost · \(time)")
        #expect(shown(CallRecord(callID: "c", outcome: .missedWhileOnCall)) == "\(time) · You were on a call")
        #expect(shown(CallRecord(callID: "c")) == time)
    }

    @Test func `the length is read out in words, not as a time of day`() {
        let spoken = CallEndText(record: CallRecord(callID: "c", outcome: .answered, length: 754), date: date).spoken

        #expect(!spoken.contains("12:34"))
        #expect(spoken.hasSuffix(time))
    }
}

struct CallDeviceChoiceTests {
    private let devices = [CallAudioDevice(id: "built-in", name: "MacBook Pro Microphone"), CallAudioDevice(id: "usb", name: "Desk Microphone")]

    @Test(arguments: [nil, "usb"])
    func `the system's choice comes first and a connected device is listed once`(chosen: String?) {
        let choices = CallDeviceChoice.choices(among: devices, chosen: chosen, missingTitle: "Missing")

        #expect(choices.map(\.id) == [nil, "built-in", "usb"])
        #expect(choices.map(\.isConnected) == [true, true, true])
    }

    @Test func `a chosen device that is not connected stays in the menu and says so`() {
        let choices = CallDeviceChoice.choices(among: devices, chosen: "headset", missingTitle: "Missing")

        #expect(choices.last == CallDeviceChoice(id: "headset", title: "Missing", isConnected: false))
    }
}
