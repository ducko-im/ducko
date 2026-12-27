import DuckoCore
import SwiftUI

/// The bubble of a call in its chat: what the call is doing and its controls while it is open, and how it went after that.
struct CallMessageBubble: View {
    /// The width of the widest symbol, so the text begins at one place in every call.
    private static let symbolWidth: CGFloat = 17

    @Environment(AppEnvironment.self) private var environment
    @Environment(CallVideoModel.self) private var video: CallVideoModel?
    let message: ChatMessage
    let record: CallRecord
    /// Nil once the call is over.
    let status: CallStatus?
    var notice: CallNotice?

    /// The call while this device placed it or is in it.
    private var controlledCall: Call? {
        status?.hasControls == true ? environment.callService.call(messageID: message.id) : nil
    }

    /// Whether the status is too long for a button beside it. A click on the bubble shows the video then too.
    private var statusTakesWholeLine: Bool {
        status?.isWarning == true || video?.isWaitingLong == true
    }

    private var symbol: String {
        record.media.contains(.video) ? "video" : "phone"
    }

    var body: some View {
        let call = controlledCall
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 9) {
                Image(systemName: symbol)
                    .foregroundStyle(record.isMissed ? Palette.missedCallMark : Palette.bubbleText(isOutgoing: message.isOutgoing))
                    .frame(width: Self.symbolWidth)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 0) {
                    Text(record.title)
                        .singleLine()

                    Group {
                        if let status {
                            CallStatusText(status: status, addition: call != nil && video?.isWaitingLong == true ? "Waiting for the other app" : nil)
                                .foregroundStyle(statusStyle(status))
                                .accessibilityIdentifier("call-status")
                        } else {
                            let ended = CallEndText(record: record, date: message.timestamp)
                            Text(ended.shown)
                                .monospacedDigit()
                                .singleLine()
                                // A long reason is cut short before the time after it.
                                .truncationMode(.middle)
                                .foregroundStyle(Palette.bubbleSecondaryText(isOutgoing: message.isOutgoing))
                                .accessibilityLabel(ended.spoken)
                        }
                    }
                    .font(.caption)
                }
                .frame(maxWidth: call == nil ? nil : .infinity, alignment: .leading)

                if call?.isPeerShowing == true, !statusTakesWholeLine {
                    ShowVideoButton(isOnSentBubble: message.isOutgoing)
                }
            }

            if let call {
                CallControls(call: call, isOnSentBubble: message.isOutgoing, popoverEdge: .top)
            }

            if let notice {
                CallNoticeView(notice: notice, color: Palette.callWarningText(isOutgoing: message.isOutgoing))
                    .frame(maxWidth: CallControls.width)
            }
        }
        // The controls reach from edge to edge, whatever the status says.
        .frame(width: status?.hasControls == true ? CallControls.width : nil, alignment: .leading)
        .modifier(BubbleChrome(isOutgoing: message.isOutgoing))
        .foregroundStyle(Palette.bubbleText(isOutgoing: message.isOutgoing))
        // Does the same as Show Video, over a larger area.
        .gesture(TapGesture().onEnded { video?.showWindow() }, isEnabled: call?.isPeerShowing == true)
    }

    private func statusStyle(_ status: CallStatus) -> AnyShapeStyle {
        status.isWarning
            ? AnyShapeStyle(Palette.callWarningText(isOutgoing: message.isOutgoing))
            : Palette.bubbleSecondaryText(isOutgoing: message.isOutgoing)
    }
}

/// How a call went and when it began, as one line below its title.
struct CallEndText: Equatable {
    let shown: String
    /// The line with the length in words.
    let spoken: String

    init(record: CallRecord, date: Date) {
        let time = date.formatted(date: .omitted, time: .shortened)
        // A missed call has no length to lead with, and when it came is what the user looks for.
        func line(_ detail: String?) -> String {
            let parts = record.isMissed ? [time, detail] : [detail, time]
            return parts.compactMap(\.self).joined(separator: " · ")
        }
        self.shown = line(record.detail)
        guard let length = record.length, let detail = record.detail else {
            self.spoken = shown
            return
        }
        self.spoken = line(detail.replacing(CallRecord.time(length), with: CallRecord.spokenTime(length), maxReplacements: 1))
    }
}
