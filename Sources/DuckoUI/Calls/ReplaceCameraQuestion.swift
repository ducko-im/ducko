import DuckoCore
import SwiftUI

/// Asks before the user's screen takes the place of their camera, since the other app shows one video at a time.
struct ReplaceCameraQuestion: View {
    @Environment(CallVideoModel.self) private var video
    let partnerName: String
    let close: () -> Void
    var onShare: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Your screen replaces your camera")
                    .font(.headline)
                Text("\(partnerName)’s app shows one video at a time. Your camera comes back when you stop sharing.")
            }
            .fixedSize(horizontal: false, vertical: true)

            HStack {
                Spacer()
                Button("Cancel", action: close)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("call-share-cancel")
                Button("Share Screen") {
                    video.shareInPlaceOfCamera()
                    close()
                    onShare()
                }
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("call-share-confirm")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .containerAccessibilityIdentifier("call-share-question")
    }
}
