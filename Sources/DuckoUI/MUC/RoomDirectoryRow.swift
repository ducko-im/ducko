import DuckoCore
import SwiftUI

/// A row of the Join Room window's room list: the room's name over its address, and how many people are in it when
/// the directory says.
struct RoomDirectoryRow: View {
    let entry: RoomDirectoryEntry

    var body: some View {
        let name = entry.name?.collapsedToOneLine
        HStack(spacing: 10) {
            Image(systemName: "number")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 1) {
                Text(name ?? entry.jidString)
                    .singleLine()
                if name != nil {
                    Text(entry.jidString)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .singleLine()
                }
            }

            Spacer()

            if let userCount = entry.userCount {
                Text(userCount == 1 ? "1 person" : "\(userCount) people")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}
