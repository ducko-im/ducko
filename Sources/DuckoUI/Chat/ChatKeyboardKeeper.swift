import AppKit
import SwiftUI

/// Puts the chat window's keyboard where `ChatKeyboardPolicy` says when the user comes back to the window, when
/// another tab is picked, and once a sheet, a quiet opening or a search has ended. A change of `composerFocusRequest`
/// gives the selected tab's message field the keyboard, as when the user closes an edit of a sent message.
/// `requestSearchField` asks the selected tab's find bar field to take the keyboard. A key typed while nothing that
/// takes text has the keyboard goes to `messageField`.
struct ChatKeyboardKeeper: NSViewRepresentable {
    let selectedKey: ConversationKey?
    let isOpeningQuietly: Bool
    /// Whether the selected tab's find bar is shown.
    let isSearching: Bool
    /// Changes whenever the selected tab asks for its message field to take the keyboard back.
    let composerFocusRequest: Int
    let messageField: MessageFieldReference
    let requestSearchField: () -> Void

    func makeNSView(context _: Context) -> ChatKeyboardKeeperView {
        ChatKeyboardKeeperView(
            selectedKey: selectedKey, isOpeningQuietly: isOpeningQuietly, isSearching: isSearching, composerFocusRequest: composerFocusRequest,
            messageField: messageField
        )
    }

    func updateNSView(_ view: ChatKeyboardKeeperView, context _: Context) {
        view.requestSearchField = requestSearchField
        view.update(selectedKey: selectedKey, isOpeningQuietly: isOpeningQuietly, isSearching: isSearching, composerFocusRequest: composerFocusRequest)
    }
}

// MARK: - ChatKeyboardKeeperView

/// Finds the window it is in and follows that window gaining and losing the keyboard, and the keys typed in it.
final class ChatKeyboardKeeperView: NSView {
    var requestSearchField: () -> Void = {}
    private let messageField: MessageFieldReference
    private var selectedKey: ConversationKey?
    private var isOpeningQuietly: Bool
    private var isSearching: Bool
    private var composerFocusRequest: Int
    /// Set when the window opens, another tab is picked or the find bar closes, until a field of the shown tab is asked
    /// to take the keyboard, or something else the user types in keeps it.
    private var isFieldDue = false
    /// What had the keyboard when the window last lost it.
    private var savedFocus: KeyboardFocus?
    private var observers: [NSObjectProtocol] = []
    private var keyMonitor: Any?

    init(selectedKey: ConversationKey?, isOpeningQuietly: Bool, isSearching: Bool, composerFocusRequest: Int, messageField: MessageFieldReference) {
        self.selectedKey = selectedKey
        self.isOpeningQuietly = isOpeningQuietly
        self.isSearching = isSearching
        self.composerFocusRequest = composerFocusRequest
        self.messageField = messageField
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    isolated deinit {
        stopObserving()
    }

    func update(selectedKey: ConversationKey?, isOpeningQuietly: Bool, isSearching: Bool, composerFocusRequest: Int) {
        let pickedTab = selectedKey != self.selectedKey
        let quietOpeningEnded = self.isOpeningQuietly && !isOpeningQuietly
        // The find bar's field took the keyboard, and goes with the bar.
        let searchEnded = !pickedTab && self.isSearching && !isSearching
        // A newly picked tab's count is its own, not a request.
        let composerRequested = !pickedTab && self.composerFocusRequest != composerFocusRequest
        self.selectedKey = selectedKey
        self.isOpeningQuietly = isOpeningQuietly
        self.isSearching = isSearching
        self.composerFocusRequest = composerFocusRequest
        if composerRequested {
            focusMessageField()
        }
        if pickedTab {
            // What had the keyboard belongs to the tab that was left, whose views the new tab reuses.
            savedFocus = nil
        }
        if pickedTab || searchEnded {
            isFieldDue = true
        }
        if pickedTab || quietOpeningEnded || searchEnded {
            reconcileAfterUpdate()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stopObserving()
        guard let window else { return }
        isFieldDue = true
        observe(NSWindow.didBecomeKeyNotification, of: window) {
            $0.reconcile()
            $0.activateTextInput()
        }
        observe(NSWindow.didResignKeyNotification, of: window) { $0.saveFocus() }
        observe(NSWindow.didEndSheetNotification, of: window) { $0.reconcileAfterUpdate() }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return redirectTyping(event)
        }
        // The window can have the keyboard already.
        reconcileAfterUpdate()
    }

    /// Waits for the views to show the change first, so a newly picked tab's field is the one asked.
    private func reconcileAfterUpdate() {
        Task { [weak self] in self?.reconcile() }
    }

    private func reconcile() {
        guard let window else { return }
        let action = ChatKeyboardPolicy.action(
            isKey: window.isKeyWindow,
            hasSheet: window.attachedSheet != nil,
            isOpeningQuietly: isOpeningQuietly,
            holder: keyboardHolder(in: window),
            dueField: isFieldDue ? ChatKeyboardPolicy.Field(isSearching: isSearching) : nil
        )
        switch action {
        case .leave:
            return
        case .keepTextInput:
            isFieldDue = false
        case .restore:
            savedFocus?.restore(in: window)
            if !Self.isKeyboardHeld(in: window) {
                focusMessageField()
            }
        case .focus(.message):
            focusMessageField()
        case .focus(.search):
            isFieldDue = false
            requestSearchField()
        }
    }

    /// Lets what has the keyboard take an emoji from the macOS emoji panel. The panel gives the keyboard back on a choice and
    /// inserts it right then, before the system activates the input context itself, so the emoji would be lost.
    private func activateTextInput() {
        (window?.firstResponder as? NSTextView)?.inputContext?.activate()
    }

    /// The cursor stays where the text view has it: at the end of a tab's draft once the tab is shown, and where it
    /// was before the keyboard went to an edited message.
    private func focusMessageField() {
        isFieldDue = false
        guard let window, let textView = messageField.textView else { return }
        window.makeFirstResponder(textView)
    }

    /// An edited message's text counts as the message field, so a tab picked while it is typed in gives the keyboard
    /// to the new tab's message field.
    private func keyboardHolder(in window: NSWindow) -> ChatKeyboardPolicy.Holder {
        guard Self.isKeyboardHeld(in: window), let responder = window.firstResponder else { return .window }
        guard ChatTypingPolicy.takesText(responder) else { return .view }
        return responder is ComposerTextView ? .view : .otherTextInput
    }

    /// Hands the message field the keyboard when `ChatTypingPolicy` sends `event` there, so the event then reaches the
    /// field as if typed in it.
    private func redirectTyping(_ event: NSEvent) -> NSEvent? {
        guard let window, event.window === window else { return event }
        let destination = ChatTypingPolicy.destination(
            of: ChatTypingPolicy.Key(keyCode: event.keyCode, modifiers: event.modifierFlags, characters: event.characters ?? ""),
            in: ChatTypingPolicy.WindowState(
                isKey: window.isKeyWindow, isOpeningQuietly: isOpeningQuietly, hasSheet: window.attachedSheet != nil
            ),
            responder: window.firstResponder,
            spaceActivatesControls: NSApp.isFullKeyboardAccessEnabled
        )
        guard destination != .responder, let textView = messageField.textView, window.makeFirstResponder(textView) else { return event }
        if destination == .messageFieldEnd {
            textView.setSelectedRange(NSRange(location: textView.string.utf16.count, length: 0))
        }
        // A layout pass left until after the key can set the selection again, which would put a dead key's accent in
        // on its own instead of joining the next key, so the pass runs before the key reaches the field.
        window.contentView?.layoutSubtreeIfNeeded()
        return event
    }

    private func saveFocus() {
        guard let window else { return }
        savedFocus = KeyboardFocus(in: window)
    }

    private static func isKeyboardHeld(in window: NSWindow) -> Bool {
        guard let responder = window.firstResponder else { return false }
        return responder !== window
    }

    private func observe(_ name: Notification.Name, of window: NSWindow, _ handle: @escaping @MainActor (ChatKeyboardKeeperView) -> Void) {
        observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                handle(self)
            }
        })
    }

    private func stopObserving() {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        observers = []
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
        keyMonitor = nil
    }
}
