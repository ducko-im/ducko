import DuckoCore
import SwiftUI

/// A message's time and marks over an image, on a dark strip in its corner.
struct ImageTimeStrip: View {
    let message: ChatMessage

    var body: some View {
        MessageMetadataView(message: message, style: .overImage)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Palette.imageShade, in: .capsule)
            .padding(6)
    }
}
