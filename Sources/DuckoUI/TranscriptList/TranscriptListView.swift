import AppKit
import DuckoCore
import SwiftUI

/// Where a transcript's rows are shown, which decides what a message row looks like and can do.
enum TranscriptRowContext {
    case chat(ChatWindowState)
    case history
}

/// The inputs `TranscriptListView` pushes into its coordinator on each `updateNSView`, bundled into one value so the
/// push is a single assignment.
@MainActor
struct TranscriptListInputs {
    var rows: [TranscriptRow]
    var scroller: TranscriptScroller
    var context: TranscriptRowContext
    var transcriptAttachments: TranscriptAttachments
    var environment: AppEnvironment
    /// Nil where the rows of open calls have no controls, as in Chat History.
    var callVideo: CallVideoModel?
    var openXMPPLink = OpenXMPPLinkAction { _, _ in }
    var accessibilityIdentifier: String?
    var restsShortContentAtEnd: Bool
    /// Space kept between the newest row and the bottom edge, so the row does not sit flush against what is below.
    var bottomPadding: CGFloat
    /// Whether a button to go back to the newest message shows while the view is away from it.
    var showsJumpToNewest: Bool
    var onNearOldest: () -> Void
}

/// AppKit transcript list: a view-based `NSTableView` whose cells host the SwiftUI rows. Only the rows near the screen
/// are laid out, and the list keeps its scroller's position through every change to its rows and its size.
struct TranscriptListView: NSViewRepresentable {
    @Environment(AppEnvironment.self) private var environment
    @Environment(CallVideoModel.self) private var callVideo: CallVideoModel?
    @Environment(\.openXMPPLink) private var openXMPPLink

    let rows: [TranscriptRow]
    let scroller: TranscriptScroller
    let context: TranscriptRowContext
    let transcriptAttachments: TranscriptAttachments
    var accessibilityIdentifier: String?
    var restsShortContentAtEnd = false
    var bottomPadding: CGFloat
    var showsJumpToNewest = false
    var onNearOldest: () -> Void = {}

    func makeCoordinator() -> TranscriptListCoordinator {
        TranscriptListCoordinator()
    }

    func makeNSView(context: Context) -> NSView {
        context.coordinator.container
    }

    /// The list takes the size it is offered. Sized by default, it would not go below its scroll view's content
    /// insets, so a list with few rows could not make room for a view that appears above or below it.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.update(TranscriptListInputs(
            rows: rows,
            scroller: scroller,
            context: self.context,
            transcriptAttachments: transcriptAttachments,
            environment: environment,
            callVideo: callVideo,
            openXMPPLink: openXMPPLink,
            accessibilityIdentifier: accessibilityIdentifier,
            restsShortContentAtEnd: restsShortContentAtEnd,
            bottomPadding: bottomPadding,
            showsJumpToNewest: showsJumpToNewest,
            onNearOldest: onNearOldest
        ))
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: TranscriptListCoordinator) {
        coordinator.detach()
    }
}
