import SwiftUI

/// Brings the window with what the peer shows to the front, whether it is closed or behind others.
struct ShowVideoButton: View {
    @Environment(CallVideoModel.self) private var video
    @Environment(\.colorScheme) private var colorScheme
    var isOnSentBubble = false
    var onShow: () -> Void = {}

    var body: some View {
        Button("Show Video") {
            video.showWindow()
            onShow()
        }
        .buttonStyle(ShowVideoButtonStyle(fill: Palette.callControlFill(isOnDark: isOnSentBubble || colorScheme == .dark)))
        .fixedSize()
        .accessibilityIdentifier("call-show-video")
    }
}

/// Drawn like the call's controls, since the system's buttons do not suit a bubble.
private struct ShowVideoButtonStyle: ButtonStyle {
    let fill: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(fill, in: .rect(cornerRadius: 7))
            .opacity(configuration.isPressed ? 0.7 : 1)
            .contentShape(.rect(cornerRadius: 7))
    }
}
