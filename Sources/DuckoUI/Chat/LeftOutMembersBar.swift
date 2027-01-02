import DuckoCore
import SwiftUI

/// Visible in an encrypted room once a message there left someone out, except while something waits for decisions about
/// devices. Review Devices lists their undecided devices in place. Dismiss hides it until someone else is left out.
struct LeftOutMembersBar: View {
    let windowState: ChatWindowState

    var body: some View {
        if let leftOut = windowState.shownLeftOutDevices {
            let message = Self.message(for: leftOut, ownJID: windowState.ownJID, name: windowState.memberName)
            let groups = windowState.leftOutDeviceGroups
            let hasFailed = windowState.leftOutReview?.phase == .failed
            DismissibleBanner(message: message, alignment: .firstTextBaseline, dismissalLabel: "Dismiss notice") {
                windowState.dismissLeftOutDevices()
            } accessory: {
                if windowState.offersLeftOutReview {
                    reviewButton
                }
            } details: {
                if hasFailed {
                    Text(DeviceFingerprintsLayout.unlistedText)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .accessibilityIdentifier("left-out-review-problem")
                }
                if !groups.isEmpty {
                    DeviceGroupList(groups: groups) { isApproved, row in
                        Task { await windowState.decide(isApproved, about: [row]) }
                    }
                }
            }
            .containerAccessibilityIdentifier("left-out-members-bar")
            .onChange(of: message, initial: true) {
                AccessibilityNotification.Announcement(message).post()
            }
            .onChange(of: hasFailed) {
                guard hasFailed else { return }
                AccessibilityNotification.Announcement(DeviceFingerprintsLayout.unlistedText).post()
            }
        }
    }

    private var reviewButton: some View {
        let isLoading = windowState.leftOutReview?.phase == .loading
        return Button {
            Task { await windowState.reviewLeftOutDevices() }
        } label: {
            // The title keeps its place, so the button does not change its size.
            Text("Review Devices…")
                .opacity(isLoading ? 0 : 1)
                .overlay {
                    if isLoading {
                        ProgressView()
                            .controlSize(.mini)
                    }
                }
        }
        .fixedSize()
        .disabled(isLoading)
        .accessibilityLabel("Review Devices…")
        .accessibilityValue(isLoading ? "Loading" : "")
        .accessibilityIdentifier("review-left-out-devices-button")
    }

    // MARK: - Text

    /// How many people are named before the rest are counted.
    private static let namedCount = 3

    /// Someone who can read the messages on another device is named with the new one. So is the user, who can read them on
    /// this Mac.
    static func message(for leftOut: LeftOutDevices, ownJID: String?, name: (String) -> String) -> String {
        var names = leftOut.people.prefix(namedCount).enumerated().map { index, person in
            let newDevice = person.undecidedDeviceIDs.count == 1 ? "new device" : "new devices"
            if person.jid == ownJID { return "\(index == 0 ? "Your" : "your") \(newDevice)" }
            return person.hasApprovedDevice ? "\(name(person.jid))'s \(newDevice)" : name(person.jid)
        }
        let unnamedCount = leftOut.people.count - names.count
        if unnamedCount > 0 {
            names.append(unnamedCount == 1 ? "1 other" : "\(unnamedCount) others")
        }
        // Ducko's texts are in American English whatever the Mac's region is.
        let list = names.formatted(.list(type: .and).locale(Locale(identifier: "en_US")))
        return "\(list) can't read your messages here."
    }
}
