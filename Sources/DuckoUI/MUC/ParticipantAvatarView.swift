import SwiftUI

struct ParticipantAvatarView: View {
    @Environment(\.colorScheme) private var colorScheme
    let nickname: String
    let size: CGFloat

    init(nickname: String, size: CGFloat = 28) {
        self.nickname = nickname
        self.size = size
    }

    var body: some View {
        Text(AvatarView.initials(for: nickname))
            .font(.system(size: size * 0.4, weight: .medium))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Color.forNickname(nickname, colorScheme: colorScheme), in: .circle)
    }
}
