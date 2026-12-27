import DuckoCore
import SwiftUI

/// The label of a menu item that stands for a status or an account: the status as a colored dot, and a text.
struct MenuStatusRow: View {
    let status: PresenceService.PresenceStatus
    let label: String

    var body: some View {
        HStack {
            MenuStatusDot(status: status)
            Text(label)
        }
    }
}
