import DuckoCore
import SwiftUI

/// A message's time and marks over an image, on a dark strip in its corner. In a grid's narrow tile it moves closer to the
/// edges, and where that is not enough, the marks stand below the time.
struct ImageTimeStrip: View {
    let message: ChatMessage
    let sendState: ChatMessage.SendState?

    /// The space around the strip, and the least it gets by with where room is short.
    nonisolated static let margin: CGFloat = 6
    nonisolated static let tightMargin: CGFloat = 3

    var body: some View {
        ViewThatFits(in: .horizontal) {
            Group {
                strip(stacksMarks: false, margin: Self.margin)
                strip(stacksMarks: false, margin: Self.tightMargin)
                strip(stacksMarks: true, margin: Self.tightMargin)
            }
            .alignmentGuide(.readableTime) { $0[.leading] }
            // Shrinks where nothing else fits.
            strip(stacksMarks: true, margin: Self.tightMargin)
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

extension HorizontalAlignment {
    private enum ReadableTime: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat {
            context[.leading]
        }
    }

    /// Set on a time strip only while it has the width it needs, so a layout can tell that it is not shrunk.
    static let readableTime = HorizontalAlignment(ReadableTime.self)
}
