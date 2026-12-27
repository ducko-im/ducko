import AppKit
import DuckoCore

/// Keeps the call's item in the menu bar in step with the call that runs on this device. It lives as long as the app, since
/// the item shows whether or not a window is open. The running time counts here, so that only the item is drawn each second.
@MainActor @Observable
public final class CallMenuBarModel {
    /// Whether the menu bar has the item. When the user drags it out, it stays away until the next call, or until they share a
    /// screen. Nothing else is certain to say that they share, since the shared window can be in the Dock and Ducko's windows
    /// closed.
    public var isInserted = false
    /// Stays as it was when the call ends, since the item can be drawn once more before it goes.
    private(set) var item: CallMenuBarItem?
    /// The window the item opens, from the first time on.
    @ObservationIgnored weak var popover: NSWindow?

    @ObservationIgnored private let environment: AppEnvironment
    @ObservationIgnored private var shownCallID: UUID?
    @ObservationIgnored private var nextSecond: Task<Void, Never>?

    public init(environment: AppEnvironment) {
        self.environment = environment
        Task { [weak self] in
            for await _ in Observations({ [weak self] in
                (self?.isInserted, environment.callService.current.map { ($0, environment.callPartner(of: $0).name) })
            }) {
                self?.update()
            }
        }
    }

    /// Closes the popover as Escape does. SwiftUI takes one closed with `close()` for open: the item stays highlighted, and the
    /// next click on it does nothing.
    func closePopover() {
        guard let popover, popover.isVisible else { return }
        popover.cancelOperation(nil)
    }

    private func update() {
        nextSecond?.cancel()
        let date = Date.now
        guard let call = environment.callService.current,
              let item = CallMenuBarItem(call: call, name: environment.callPartner(of: call).name, at: date) else {
            shownCallID = nil
            // Before the item goes, since SwiftUI does not close the popover of an item it has taken away.
            closePopover()
            if isInserted { isInserted = false }
            return
        }
        if self.item != item { self.item = item }
        if shownCallID != call.id {
            shownCallID = call.id
            isInserted = true
        } else if call.screen?.isOn == true, !isInserted {
            isInserted = true
        }
        guard case let .running(start) = CallStatus(call) else { return }
        let seconds = CallStatus.seconds(from: start, to: date) + 1
        nextSecond = Task { [weak self] in
            try? await Task.sleep(for: .seconds(start.addingTimeInterval(TimeInterval(seconds)).timeIntervalSince(date)))
            guard !Task.isCancelled else { return }
            self?.update()
        }
    }
}
