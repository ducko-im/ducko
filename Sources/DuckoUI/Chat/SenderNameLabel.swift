import SwiftUI

/// The nickname above a room occupant's bubble, in the occupant's own color.
struct SenderNameLabel: View {
    @Environment(\.colorScheme) private var colorScheme
    let nickname: String

    var body: some View {
        Text(nickname)
            .font(.caption)
            .fontWeight(.semibold)
            .foregroundStyle(Color.forNickname(nickname, colorScheme: colorScheme))
            .padding(.leading, 4)
    }
}
