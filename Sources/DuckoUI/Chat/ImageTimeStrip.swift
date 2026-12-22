import DuckoCore
import SwiftUI

/// A message's time and marks over an image, on a dark strip in its corner. In a grid's narrow tile it moves closer to the
/// edges, and where that is not enough, the marks stand below the time.
struct ImageTimeStrip: View {
    let message: ChatMessage
    let sendState: ChatMessage.SendState?

    var body: some View {
        ViewThatFits(in: .horizontal) {
            strip(stacksMarks: false, margin: 6)
            strip(stacksMarks: false, margin: 3)
            strip(stacksMarks: true, margin: 3)
        }
    }

    private func strip(stacksMarks: Bool, margin: CGFloat) -> some View {
        MessageMetadataView(message: message, sendState: sendState, style: .overImage, stacksMarks: stacksMarks)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Palette.imageShade, in: .rect(cornerRadius: 9))
            .padding(margin)
    }
}
