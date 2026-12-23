import DuckoCore
import Foundation

/// What a scroller needs from the list that shows its rows.
@MainActor
protocol TranscriptScrollerList: AnyObject {
    /// Whether scrolling has come to rest: no gesture or its momentum is in progress and nothing has scrolled for a
    /// moment.
    var isAtRest: Bool { get }
    /// Takes the scroller's pending request, if it has one, and moves there.
    func takePendingRequest()
    /// Puts the view at `position` at once and reports where it ended up.
    func settle(at position: TranscriptPosition)
}

extension TranscriptPosition {
    /// The line above the first new message, `id`, at the top of the view.
    static func newMessages(from id: UUID) -> TranscriptPosition {
        .reading(id: id, offset: 0)
    }
}

/// The one owner of a transcript's scroll position. It outlives the list that shows the rows, so a tab keeps its
/// place while another tab's rows are in the list.
@MainActor
final class TranscriptScroller {
    enum Request: Equatable {
        case newest
        case reveal(UUID)
        /// A reveal that stays pending until the list holds the row.
        case revealWhenShown(UUID)
        /// Puts the line above the new messages, which start at this one, at the top, or the newest message in view when
        /// they all fit. It stays pending until the list draws that line.
        case showNewMessages(UUID)
    }

    /// Whether the view is at the newest message. While a list is attached it follows the positions that list reports,
    /// so it says where the view is and never where it is heading. A request to show new messages is the exception:
    /// until the list has taken it, the newest message counts as not reached.
    private(set) var isAtNewest = true {
        didSet {
            if isAtNewest != oldValue {
                onIsAtNewestChange?()
            }
        }
    }

    /// Called when the view has arrived at the newest message or left it. A list reports from inside a view update,
    /// so what runs here must put off anything that publishes.
    var onIsAtNewestChange: (() -> Void)?

    private(set) var position = TranscriptPosition.newest
    var heights = TranscriptHeights()
    private var pendingRequest: Request?
    /// The first of the new messages the view stays with, however many follow it, until they were read or the reader
    /// scrolls.
    private var heldNewMessagesStart: UUID?
    private weak var list: (any TranscriptScrollerList)?
    /// A change waiting for scrolling to come to rest. Run once, by whichever of rest, the list detaching, or a
    /// reset comes first. A change handed over while one is waiting replaces it without running it.
    private var changeAwaitingRest: (() -> Void)?

    func scrollToNewest() {
        guard list != nil else {
            reset(to: .newest)
            return
        }
        request(.newest)
    }

    func reveal(_ id: UUID) {
        request(.reveal(id))
    }

    /// Reveals the row once the list holds it. Rows published a moment ago may not have reached the list yet. A reset or
    /// a newer request drops it.
    func revealWhenShown(_ id: UUID) {
        request(.revealWhenShown(id))
    }

    /// Asks the list to move. The view stays with new messages only from a request to show them on.
    private func request(_ request: Request) {
        heldNewMessagesStart = if case let .showNewMessages(id) = request { id } else { nil }
        pendingRequest = request
        list?.takePendingRequest()
    }

    /// Whether the list has yet to show where new messages start.
    var isShowingNewMessagesPending: Bool {
        if case .showNewMessages = pendingRequest { true } else { false }
    }

    /// Shows the new messages from their first one, `id`, on, and stays with it as more arrive. A place the reader
    /// scrolled to is kept.
    func showNewMessages(from id: UUID) {
        guard position == .newest || heldNewMessagesStart != nil else { return }
        isAtNewest = false
        request(.showNewMessages(id))
    }

    /// Stays no longer with the new messages, once they were read or the reader scrolls. The view keeps its place, and
    /// follows the newest message only when it is there.
    func releaseNewMessages() {
        heldNewMessagesStart = nil
    }

    /// Stays no longer with the new messages, and drops a request to show them the list has not taken yet.
    func cancelNewMessages() {
        heldNewMessagesStart = nil
        guard isShowingNewMessagesPending else { return }
        pendingRequest = nil
        isAtNewest = position == .newest
    }

    /// Goes past the new messages to the newest one, unless the reader scrolled away from them.
    func skipNewMessages() {
        let isHeld = heldNewMessagesStart != nil
        cancelNewMessages()
        if isHeld {
            scrollToNewest()
        }
    }

    /// Runs `change` at once when the list is at rest or there is none, otherwise once it has come to rest. Changing
    /// the rows above what is being read while the view is moving would be seen as a jump.
    func performWhenAtRest(_ change: @escaping () -> Void) {
        if list?.isAtRest ?? true {
            change()
        } else {
            changeAwaitingRest = change
        }
    }

    /// Puts the view at `position`, drops a request still to be taken, and runs a change still waiting for rest.
    func reset(to position: TranscriptPosition) {
        heldNewMessagesStart = nil
        pendingRequest = nil
        runChangeAwaitingRest()
        guard let list else {
            self.position = position
            isAtNewest = position == .newest
            return
        }
        list.settle(at: position)
    }

    // MARK: - For the list

    func attach(_ list: any TranscriptScrollerList) {
        self.list = list
    }

    /// An unselected tab must not keep a change parked behind a scroll nobody will see end.
    func detach(_ list: any TranscriptScrollerList) {
        guard self.list === list else { return }
        self.list = nil
        runChangeAwaitingRest()
    }

    /// Hands over the pending request. A reveal that waits for its row stays pending while `holdsRow` says the list
    /// lacks it, and one for new messages while `drawsLine` says it does not draw their line.
    func takeRequest(holdsRow: (UUID) -> Bool = { _ in true }, drawsLine: (UUID) -> Bool = { _ in true }) -> Request? {
        if case let .revealWhenShown(id) = pendingRequest, !holdsRow(id) { return nil }
        if case let .showNewMessages(id) = pendingRequest, !drawsLine(id) { return nil }
        defer { pendingRequest = nil }
        return pendingRequest
    }

    /// Where the list keeps the view when its rows or its size change. Showing the new messages from the first one on
    /// ends at the newest one as long as they all fit.
    var positionToKeep: TranscriptPosition {
        guard let heldNewMessagesStart, !isShowingNewMessagesPending else { return position }
        return .newMessages(from: heldNewMessagesStart)
    }

    func report(_ position: TranscriptPosition, isAtNewest: Bool) {
        self.position = position
        self.isAtNewest = isAtNewest && !isShowingNewMessagesPending
    }

    func listCameToRest() {
        runChangeAwaitingRest()
    }

    private func runChangeAwaitingRest() {
        guard let change = changeAwaitingRest else { return }
        changeAwaitingRest = nil
        change()
    }
}
