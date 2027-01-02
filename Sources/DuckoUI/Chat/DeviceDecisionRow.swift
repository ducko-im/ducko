import DuckoCore
import SwiftUI

/// A device the user decides about: its ID, its fingerprint and a button for each decision. Where the row is too narrow for
/// that, the buttons go below the fingerprint.
struct DeviceDecisionRow: View {
    struct Titles {
        var trust = "Trust"
        var refuse = "Don't Trust"
        /// The longest titles the buttons take while the row shows, so that a decision moves neither of them. Nil for a
        /// single row, which usually goes with its decision.
        var longest: (trust: String, refuse: String)? = ("Trust", "Don't Trust")
    }

    let device: OMEMODeviceInfo
    /// The device with its owner, as VoiceOver names it.
    let accessibilityName: String
    /// What the user decided, or nil before that.
    let isApproved: Bool?
    /// Why the last decision could not be stored.
    let problem: String?
    var titles = Titles()
    /// Whether Trust stands out before the user has decided.
    var suggestsTrust = false
    let decide: (_ isApproved: Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    details
                        .frame(maxWidth: .infinity, alignment: .leading)
                    buttons
                }
                VStack(alignment: .leading, spacing: 4) {
                    details
                    buttons
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let problem {
                Text(problem)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("device-problem-\(device.id)")
            }
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Device \(String(device.deviceID))")
                .font(.callout)
            Text(DeviceFingerprintsLayout.fingerprintLines(device.fingerprint))
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .fixedSize()
        }
    }

    private var buttons: some View {
        HStack(spacing: 8) {
            button(titles.refuse, longest: titles.longest?.refuse, plain: Titles().refuse, decision: false, isProminent: isApproved == false)
                .accessibilityIdentifier("refuse-device-\(device.id)")
            button(titles.trust, longest: titles.longest?.trust, plain: Titles().trust, decision: true, isProminent: isApproved ?? suggestsTrust)
                .accessibilityIdentifier("trust-device-\(device.id)")
        }
        .fixedSize()
    }

    /// `plain` is the title the button has once it is the chosen one, since nothing waits for a decision already made.
    private func button(_ title: String, longest: String?, plain: String, decision: Bool, isProminent: Bool) -> some View {
        Button {
            decide(decision)
        } label: {
            ZStack {
                if let longest {
                    Text(longest).hidden()
                    chosen(plain).hidden()
                }
                if isApproved == decision {
                    chosen(title)
                } else {
                    Text(title)
                }
            }
            .foregroundStyle(isProminent ? AnyShapeStyle(.foreground) : AnyShapeStyle(Color(nsColor: .labelColor)))
            .accessibilityHidden(true)
        }
        // The fill makes a button that does not stand out look like a bordered one. With another style, or a label that
        // accessibility reads, a press would make it another element, and VoiceOver would lose its place.
        .buttonStyle(.borderedProminent)
        .tint(isProminent ? nil : Color(nsColor: .tertiarySystemFill))
        .accessibilityLabel("\(title), \(accessibilityName)")
        .accessibilityInputLabels([title, "\(title), \(accessibilityName)"])
        .accessibilityAddTraits(isApproved == decision ? .isSelected : [])
    }

    /// The title of the decision the user made. The mark tells it where the accent color does not, as in a window behind
    /// the one the user compares the fingerprint with.
    private func chosen(_ title: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "checkmark")
                .imageScale(.small)
            Text(title)
        }
    }
}
