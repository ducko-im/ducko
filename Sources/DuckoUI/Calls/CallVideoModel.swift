import AppKit
import DuckoCore
import SwiftUI

/// What the pictures of a call need beyond the call itself: whether the video window is open, which previews of the user's
/// camera are on screen, and the view that draws a picture. It lives as long as the app, since a picture can arrive while no
/// window is open.
@MainActor @Observable
public final class CallVideoModel {
    /// Draws a picture whole and centered, with left and right swapped when it is mirrored.
    public typealias DrawPicture = @MainActor (_ picture: any CallPicture, _ isMirrored: Bool) -> AnyView

    /// How long the other app may take the user's picture without a word about it. Ducko does so at once, while another app
    /// can ask its user first.
    static let quietWait: Duration = .seconds(2)

    /// Whether the video window is open, in the Dock included.
    public private(set) var isWindowOpen = false
    /// Whether the user's picture or screen has been waiting for the other app for long enough to say so.
    private(set) var isWaitingLong = false

    let drawPicture: DrawPicture
    /// Opens the video window, in front when the user asked for it and otherwise without interrupting.
    @ObservationIgnored public var openWindow: ((_ isAskedFor: Bool) -> Void)?
    @ObservationIgnored public var closeWindow: (() -> Void)?

    @ObservationIgnored let calls: CallService
    /// When the user last stopped sharing, by whatever way.
    @ObservationIgnored private(set) var sharingEnded: ContinuousClock.Instant?
    /// The call whose video window the user closed. Only they bring it back.
    @ObservationIgnored private var dismissedCallID: UUID?
    @ObservationIgnored private var visiblePreviews: Set<UUID> = []
    @ObservationIgnored private var waiting: Task<Void, Never>?
    @ObservationIgnored private var announcedNotice: CallNotice?
    @ObservationIgnored private var sharing: CallSharing?
    @ObservationIgnored private let partnerName: (Call) -> String

    public init(environment: AppEnvironment, drawPicture: @escaping DrawPicture) {
        self.calls = environment.callService
        self.partnerName = { environment.callPartner(of: $0).name }
        self.drawPicture = drawPicture
        Task { [weak self, calls] in
            for await _ in Observations({ calls.current }) {
                self?.followCall()
            }
        }
    }

    func followCall() {
        let call = calls.current
        followPicture(of: call)
        followWait(of: call)
        followSharing(in: call)
        followNotice(call.flatMap(CallNotice.init))
    }

    // MARK: - The Window

    private func followPicture(of call: Call?) {
        guard let call, call.isPeerShowing else {
            guard isWindowOpen else { return }
            isWindowOpen = false
            closeWindow?()
            return
        }
        // A window that opens closes the popover of a preview, and the camera goes off with it.
        guard !isWindowOpen, visiblePreviews.isEmpty, call.id != dismissedCallID, let openWindow else { return }
        isWindowOpen = true
        openWindow(false)
    }

    /// Brings the window to the front, also when it is open behind others. Without anything to see it does nothing.
    func showWindow() {
        guard let call = calls.current, call.isPeerShowing, let openWindow else { return }
        dismissedCallID = nil
        isWindowOpen = true
        openWindow(true)
    }

    /// Notes that the window closed. The call goes on without it.
    func windowClosed() {
        guard isWindowOpen else { return }
        isWindowOpen = false
        dismissedCallID = calls.current?.id
    }

    // MARK: - The Preview

    /// Turns the camera on for a preview that came on screen. It goes off with the last preview, unless the user turned it on for
    /// the peer.
    func previewAppeared(_ id: UUID) {
        visiblePreviews.insert(id)
        // What stands in the way of the camera, the preview reads from the call.
        calls.openCamera()
    }

    func previewDisappeared(_ id: UUID) {
        guard visiblePreviews.remove(id) != nil, visiblePreviews.isEmpty else { return }
        if calls.current?.camera?.isOn != true { calls.closeCamera() }
        followPicture(of: calls.current)
    }

    // MARK: - Words

    private func followWait(of call: Call?) {
        guard call?.isWaitingForPeer == true else {
            waiting?.cancel()
            waiting = nil
            if isWaitingLong { isWaitingLong = false }
            return
        }
        guard waiting == nil else { return }
        waiting = Task { [weak self] in
            try? await Task.sleep(for: Self.quietWait)
            guard !Task.isCancelled else { return }
            self?.isWaitingLong = true
        }
    }

    private func followSharing(in call: Call?) {
        let sharing = call.map(CallSharing.init)
        guard sharing != self.sharing else { return }
        if self.sharing?.own != nil, sharing?.own == nil { sharingEnded = .now }
        if let call, let text = sharing?.announcement(since: self.sharing, name: partnerName(call)) { NSAccessibility.announce(text) }
        self.sharing = sharing
    }

    /// Reads a new notice out once, however many places show it.
    private func followNotice(_ notice: CallNotice?) {
        guard notice != announcedNotice else { return }
        announcedNotice = notice
        if let notice { NSAccessibility.announce(notice.text) }
    }
}

extension Call {
    /// Whether the peer sends something to look at.
    var isPeerShowing: Bool {
        peerPicture != nil || peerScreen != nil
    }

    /// Whether the other app has not taken the user's picture or screen yet.
    var isWaitingForPeer: Bool {
        if case .waiting = camera?.use { return true }
        if case .waiting = screen?.use { return true }
        return false
    }
}
