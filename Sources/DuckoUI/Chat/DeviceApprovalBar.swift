import DuckoCore
import SwiftUI

/// Visible while something waits for the user's decisions about devices. It names the reason and lists the devices with
/// their fingerprints. Once all are decided and someone can read what waited, that goes out and the bar goes. With every
/// device refused, the bar stays, so that the user can change a decision. Dismiss leaves the text in the composer.
struct DeviceApprovalBar: View {
    let windowState: ChatWindowState

    /// What VoiceOver is told, again when something else is held.
    private struct Notice: Equatable {
        let approvalID: DeviceApproval.ID
        let message: String
    }

    var body: some View {
        if let approval = windowState.shownDeviceApproval {
            let message = approval.message(contactName: windowState.displayName)
            DismissibleBanner(message: message, symbol: "lock.fill", alignment: .firstTextBaseline, dismissalLabel: "Dismiss notice") {
                windowState.endDeviceApproval()
            } accessory: {
                if offersReview(approval) {
                    Button("Review…") {
                        windowState.isShowingDeviceFingerprints = true
                    }
                    .accessibilityIdentifier("review-devices-button")
                } else if approval.rows.count > 1, !approval.undecidedRows.isEmpty {
                    approveAllButton(approval)
                }
            } details: {
                if !offersReview(approval) {
                    deviceList(approval)
                }
            }
            .containerAccessibilityIdentifier("device-approval-bar")
            .onChange(of: Notice(approvalID: approval.id, message: message), initial: true) {
                AccessibilityNotification.Announcement(message).post()
            }
        }
    }

    /// Once the user refused every device of a contact, the fingerprint sheet is where to change that, also for those
    /// refused earlier. In a room, whose sheet does not list the members' devices, the rows stay.
    private func offersReview(_ approval: DeviceApproval) -> Bool {
        approval.contactJID != nil && approval.undecidedRows.isEmpty && !approval.hasApprovedDevice
    }

    private func approveAllButton(_ approval: DeviceApproval) -> some View {
        Button(approval.approveAllTitle) {
            decide(true, about: approval.undecidedRows)
        }
        .buttonStyle(.borderedProminent)
        .fixedSize()
        .accessibilityIdentifier("trust-all-devices-button")
    }

    private func deviceList(_ approval: DeviceApproval) -> some View {
        DeviceGroupList(
            groups: windowState.deviceGroups(of: approval), titles: approval.titles(of:), suggestsTrust: approval.rows.count == 1
        ) { isApproved, row in
            decide(isApproved, about: [row])
        }
    }

    private func decide(_ isApproved: Bool, about rows: [DeviceApproval.Row]) {
        Task { await windowState.decide(isApproved, about: rows) }
    }
}
