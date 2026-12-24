import SwiftUI

/// The secondary account-disambiguation label rendered beside a contact, room or tab name when the same address is
/// rostered, listed as a room, or open in tabs, under more than one account. Shared so the rows and the chat tab chip
/// style it identically.
struct AccountLabelText: View {
    let label: String

    var body: some View {
        Text(label)
            .font(.caption2)
            .foregroundStyle(.secondary)
            .singleLine()
    }
}
