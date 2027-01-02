import SwiftUI

/// The devices the user decides about, grouped by owner, in a bar above the message field. It scrolls once it gets too tall
/// for that.
struct DeviceGroupList: View {
    /// How tall the list gets before it scrolls: about four devices, and a bit of what follows.
    private static let tallest: CGFloat = 236
    /// How far a low window shrinks the list: to about one device.
    private static let shortest: CGFloat = 64

    let groups: [DeviceApproval.Group]
    var titles: (DeviceApproval.Row) -> DeviceDecisionRow.Titles = { _ in DeviceDecisionRow.Titles() }
    /// Whether Trust stands out before the user has decided.
    var suggestsTrust = false
    let decide: (_ isApproved: Bool, DeviceApproval.Row) -> Void

    var body: some View {
        HeightLimit(minimum: Self.shortest, maximum: Self.tallest) {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(groups) { group in
                        VStack(alignment: .leading, spacing: 4) {
                            if let heading = group.heading {
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(heading)
                                        .font(.callout.weight(.semibold))
                                        .singleLine()
                                        .accessibilityAddTraits(.isHeader)
                                    if let address = group.address {
                                        Text(address)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .singleLine()
                                            .accessibilityIdentifier("device-owner-address-\(group.id)")
                                    }
                                }
                            }
                            VStack(alignment: .leading, spacing: 8) {
                                ForEach(group.rows) { row in
                                    deviceRow(row, in: group)
                                }
                                if group.lacksUsableKeys {
                                    Text("No usable keys")
                                        .font(.callout)
                                        .foregroundStyle(.secondary)
                                        .accessibilityIdentifier("no-usable-keys-\(group.id)")
                                }
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private func deviceRow(_ row: DeviceApproval.Row, in group: DeviceApproval.Group) -> some View {
        DeviceDecisionRow(
            device: row.device, accessibilityName: group.accessibilityName(of: row), isApproved: row.isApproved, problem: row.problem,
            titles: titles(row), suggestsTrust: suggestsTrust
        ) { isApproved in
            decide(isApproved, row)
        }
    }
}
