import DuckoCore
import SwiftUI

/// What a file being sent or received is doing. Its bubble says so itself: an upload has no message yet to speak for
/// it, and a file sent directly has no server holding it.
enum TransferStatus: Equatable {
    /// Waiting for the contact, as the chat names them, to accept.
    case waiting(recipient: String)
    /// An upload queued behind the other files sent with it.
    case waitingToUpload
    /// `rate` is `nil` until the upload has moved bytes long enough to tell.
    case uploading(progress: Double, rate: TransferRate?)
    /// `rate` is `nil` until the transfer has moved bytes long enough to tell.
    case sending(progress: Double, rate: TransferRate?)
    /// `progress` is `nil` until the first bytes arrive, and `rate` until they have arrived long enough to tell.
    case receiving(progress: Double?, rate: TransferRate?)
    case failed(String)
    case sent

    /// The state as the status line shows it, which is also what VoiceOver reads as its label.
    var text: String {
        switch self {
        case let .waiting(recipient): "Waiting for \(recipient) to accept…"
        case .waitingToUpload: "Waiting to upload…"
        case .uploading: "Uploading…"
        case .sending: "Sending directly…"
        case .receiving: "Receiving…"
        case let .failed(reason): reason
        case .sent: "Sent directly"
        }
    }

    /// Whether nothing is under way or failed, so the bubble shows the message's time in its place.
    var isSettled: Bool {
        switch self {
        case .sent: true
        case .waiting, .waitingToUpload, .uploading, .sending, .receiving, .failed: false
        }
    }

    /// Whether `status` is settled, as no status at all is.
    static func isSettled(_ status: TransferStatus?) -> Bool {
        status?.isSettled ?? true
    }

    /// Whether a sent message's failure is marked beside its bubble: one no slot shows already.
    static func marksFailureBeside(_ message: ChatMessage, status: TransferStatus?) -> Bool {
        guard message.isOutgoing, message.errorText != nil else { return false }
        if case .failed = status { return false }
        return true
    }

    /// How far the transfer is, and its rate and time left once known. Empty for a state that moves no bytes.
    var accessibilityValue: String {
        switch self {
        case let .uploading(progress, rate), let .sending(progress, rate): Self.progressText(progress, rate: rate)
        case let .receiving(progress, rate): progress.map { Self.progressText($0, rate: rate) } ?? ""
        case .waiting, .waitingToUpload, .failed, .sent: ""
        }
    }

    private static func progressText(_ progress: Double, rate: TransferRate?) -> String {
        let percent = progress.formatted(.percent.precision(.fractionLength(0)))
        guard let rate else { return percent }
        return "\(percent), \(rate.displayText)"
    }

    /// What the bubble of a file being received says.
    static func receiving(_ transfer: FileTransferService.ActiveTransfer) -> TransferStatus {
        if case let .transferring(progress) = transfer.state { return .receiving(progress: progress, rate: transfer.rate) }
        return .receiving(progress: nil, rate: nil)
    }

    /// What the bubble of a file being uploaded says, or `nil` once its message took the bubble's place. `isRunning`
    /// tells an upload that runs from one still waiting its turn.
    static func sending(_ transfer: FileTransferService.ActiveTransfer, isRunning: Bool) -> TransferStatus? {
        switch transfer.state {
        case .requestingSlot: isRunning ? .uploading(progress: 0, rate: nil) : .waitingToUpload
        case let .uploading(progress): .uploading(progress: progress, rate: transfer.rate)
        case let .failed(reason): .failed(reason)
        case .completed, .negotiating, .connectingTransport, .transferring, .awaitingAcceptance, .completedTransfer, .received: nil
        }
    }

    /// `nil` for anything but a file this account sent directly, and for one whose transfer was cut off by a shutdown
    /// with no requested disconnect, of which nothing is known. A requested disconnect, quitting included, stores that
    /// the transfer stopped when you went offline. `recipientName` is the chat's name.
    static func resolve(
        for message: ChatMessage, transfer: FileTransferService.ActiveTransfer?, recipientName: String
    ) -> TransferStatus? {
        guard message.directlySentFileURL != nil else { return nil }
        // The stored outcome comes first, so a row reads the same while the app runs as after a relaunch.
        if let errorText = message.errorText { return .failed(errorText) }
        if message.isDelivered { return .sent }
        switch transfer?.state {
        case .negotiating, .awaitingAcceptance: return .waiting(recipient: recipientName)
        case .connectingTransport: return .sending(progress: 0, rate: nil)
        case let .transferring(progress): return .sending(progress: progress, rate: transfer?.rate)
        case let .failed(reason): return .failed(reason)
        case .completedTransfer: return .sent
        case .requestingSlot, .uploading, .completed, .received, nil: return nil
        }
    }
}

/// One line inside a file's bubble, below the file: the transfer's state with Stop while it is under way, its reason
/// with Retry and Remove once it failed, and the message's time and marks once it settled. Over an image's tile in a
/// grid, the same state and buttons are stacked on a dark shade, until the transfer settles.
struct TransferSlotView: View {
    enum Layout {
        case line
        case tile
    }

    let status: TransferStatus?
    /// The message's time and marks, which the slot shows once the transfer settled, or `nil` where they sit elsewhere:
    /// in the corner of the message's text, or over a grid's tile.
    let metadata: MessageMetadataView?
    let isOutgoing: Bool
    /// Each is offered only when given. The History window gives none.
    var stopTransfer: (() -> Void)?
    var retryTransfer: (() -> Void)?
    var removeTransfer: (() -> Void)?
    var layout = Layout.line

    /// Fits the tallest state, the one with a progress bar, so the bubble keeps its height from one state to the next.
    static let lineHeight: CGFloat = 20

    /// What the stop button says, or `nil` when the slot shows none: without a way to stop the transfer, or once it has
    /// ended.
    var stopLabel: String? {
        guard stopTransfer != nil else { return nil }
        switch status {
        case .waiting, .sending: return "Stop sending"
        case .waitingToUpload, .uploading: return "Stop uploading"
        case .receiving: return "Stop receiving"
        case .failed, .sent, nil: return nil
        }
    }

    /// The status the line shows. A sent file says so only where the slot has no time to show instead.
    private var shownStatus: TransferStatus? {
        if status == .sent, metadata != nil { return nil }
        return status
    }

    /// The time and marks, shown once the transfer settled: neither under way nor failed.
    private var shownMetadata: MessageMetadataView? {
        TransferStatus.isSettled(status) ? metadata : nil
    }

    /// Over a tile's shade, the slot is drawn as it is on a sent message's bubble.
    private var isOnDark: Bool {
        isOutgoing || layout == .tile
    }

    var body: some View {
        switch layout {
        case .line:
            line
        case .tile:
            tileShade
        }
    }

    @ViewBuilder
    private var line: some View {
        if shownStatus != nil || shownMetadata != nil {
            HStack(spacing: 6) {
                if let shownStatus {
                    statusLine(shownStatus)
                }
                Spacer(minLength: 0)
                controls
                shownMetadata
            }
            .frame(height: Self.lineHeight)
        }
    }

    @ViewBuilder
    private var tileShade: some View {
        if let shownStatus, !shownStatus.isSettled {
            VStack(spacing: 6) {
                statusLine(shownStatus)
                HStack(spacing: 10) {
                    controls
                }
            }
            .multilineTextAlignment(.center)
            .padding(6)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // A style alone would be drawn in the shape of the grid, rounding each tile's shade on its own.
            .background(Palette.imageShade, in: .rect)
        }
    }

    @ViewBuilder
    private var controls: some View {
        if let stopTransfer, let stopLabel {
            symbolButton(stopLabel, systemImage: "xmark.circle.fill", action: stopTransfer)
                .foregroundStyle(Palette.bubbleSecondaryText(isOutgoing: isOnDark))
                .accessibilityIdentifier("stop-direct-transfer-button")
        }
        if case .failed = status {
            if let retryTransfer {
                failureButton("Retry", systemImage: "arrow.clockwise.circle.fill", action: retryTransfer)
                    .accessibilityIdentifier("retry-transfer-button")
            }
            if let removeTransfer {
                failureButton("Remove", systemImage: "xmark.circle.fill", action: removeTransfer)
                    .accessibilityIdentifier("remove-transfer-button")
            }
        }
    }

    /// A word in the line. A narrow tile has no room for two of them, so it shows symbols.
    private func failureButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Group {
            switch layout {
            case .line:
                Button(action: action) {
                    Text(title)
                        .underline()
                }
                .buttonStyle(.plain)
                .font(.caption2)
            case .tile:
                symbolButton(title, systemImage: systemImage, action: action)
                    .font(.title2)
            }
        }
        .foregroundStyle(Palette.bubbleText(isOutgoing: isOnDark))
    }

    private func symbolButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(title, systemImage: systemImage, action: action)
            .labelStyle(.iconOnly)
            .buttonStyle(.plain)
            .tooltip(title)
    }

    /// The text and progress, read as one element whose label and value come from the status, so reading it never
    /// waits on the slot's own update. The buttons stay apart from it, so they can be pressed.
    private func statusLine(_ status: TransferStatus) -> some View {
        let stack = layout == .line ? AnyLayout(HStackLayout(spacing: 6)) : AnyLayout(VStackLayout(spacing: 6))
        return Group {
            switch status {
            case .waiting, .waitingToUpload:
                stack {
                    ProgressView()
                        .controlSize(.mini)
                    Text(status.text)
                        .singleLine()
                }
            case let .uploading(progress, rate), let .sending(progress, rate):
                stack {
                    Text(status.text)
                        .singleLine()
                    progressBar(progress)
                    rateText(rate)
                }
            case let .receiving(progress, rate):
                stack {
                    if let progress {
                        progressBar(progress)
                    } else {
                        ProgressView()
                            .controlSize(.mini)
                    }
                    Text(status.text)
                        .singleLine()
                    rateText(rate)
                }
            case let .failed(reason):
                // The reason may be cut short. The tooltip and VoiceOver give it in full.
                failureLine(reason)
                    .foregroundStyle(isOnDark ? Palette.bubbleText(isOutgoing: true) : .red)
            case .sent:
                Text(status.text)
                    .singleLine()
            }
        }
        .font(.caption2)
        .foregroundStyle(Palette.bubbleSecondaryText(isOutgoing: isOnDark))
        // The accent would vanish on a sent bubble's color or a tile's shade.
        .tint(isOnDark ? Palette.bubbleText(isOutgoing: true) : nil)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(status.text)
        .accessibilityValue(status.accessibilityValue)
        .accessibilityIdentifier("direct-transfer-status")
    }

    /// A tile narrows below the bar's width in a narrow window, and the bar narrows with it.
    @ViewBuilder
    private func progressBar(_ fraction: Double) -> some View {
        switch layout {
        case .line:
            ProgressBar(fraction: fraction)
                .frame(width: 80)
        case .tile:
            ProgressBar(fraction: fraction)
                .frame(maxWidth: 80)
        }
    }

    /// The narrowest tile's content that shows a failure's reason as text.
    private static let minReasonWidth: CGFloat = 80

    /// A line's reason is cut to one line. A tile has room for a few, all within its fixed size, and a narrow one shows
    /// the mark alone.
    @ViewBuilder
    private func failureLine(_ reason: String) -> some View {
        let mark = Image(systemName: "exclamationmark.triangle.fill")
        switch layout {
        case .line:
            HStack(spacing: 4) {
                mark
                Text(joiningLines: reason)
                    .singleLine()
            }
        case .tile:
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 4) {
                    mark
                    Text(joiningLines: reason)
                        .lineLimit(3)
                }
                .frame(idealWidth: Self.minReasonWidth)
                mark
            }
            // The tooltip is easier to find across the tile than on the mark alone.
            .frame(maxWidth: .infinity)
            .help(reason)
        }
    }

    @ViewBuilder
    private func rateText(_ rate: TransferRate?) -> some View {
        if let rate {
            Text(rate.displayText)
                .monospacedDigit()
                .singleLine()
        }
    }
}
