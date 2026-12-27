import DuckoCore
import SwiftUI

/// What the peer of the running call shows, with the user's own picture in the corner and the call's controls in the title
/// bar. An ordinary window: closing it leaves the call running.
public struct CallVideoWindow: View {
    public static let id = "call-video"

    @Environment(AppEnvironment.self) private var environment
    @Environment(CallVideoModel.self) private var video

    public init() {}

    public var body: some View {
        let call = environment.callService.current
        let partner = call.map { environment.callPartner(of: $0) }
        CallStage(call: call, partnerName: partner?.name ?? "")
            .frame(
                minWidth: CallWindowFrame.minPicture.width, maxWidth: .infinity,
                minHeight: CallWindowFrame.minPicture.height, maxHeight: .infinity
            )
            .navigationTitle(partner?.name ?? "Video")
            .background { RunningTimeSubtitle(call: call) }
            .toolbar {
                // With a toolbar the title bar is as high as the controls need and shows the time below the name.
                ToolbarItem { Color.clear.frame(width: 1, height: 1).accessibilityHidden(true) }
                    .sharedBackgroundVisibility(.hidden)
            }
            .background {
                TitleBarAccessory(content: TitleBarControls(call: call).environment(environment).environment(video))
            }
    }
}

/// The call's controls, after what needs the user's attention.
private struct TitleBarControls: View {
    let call: Call?

    var body: some View {
        HStack(spacing: 10) {
            if let call {
                if let warning = CallWarning(call), !warning.isToldByNotice {
                    Text(warning.text)
                        .fontWeight(.medium)
                        .foregroundStyle(Palette.callWarningText(isOutgoing: false))
                        .accessibilityIdentifier("call-video-warning")
                }
                CallControls(call: call)
            }
        }
        .fixedSize()
        .padding(.trailing, 8)
        .containerAccessibilityIdentifier("call-video-controls")
    }
}

/// The time the call has run, below the title. A view of its own, so that nothing else is drawn anew each second.
private struct RunningTimeSubtitle: View {
    let call: Call?

    var body: some View {
        if let status = call.flatMap(CallStatus.init), case let .running(start) = status {
            TimelineView(.periodic(from: start, by: 1)) { context in
                Color.clear
                    .navigationSubtitle(status.text(at: context.date))
            }
        }
    }
}
