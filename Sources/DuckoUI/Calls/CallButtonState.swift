import DuckoCore
import Foundation

/// What the call button of a chat does right now.
enum CallButtonState: Equatable {
    /// The chat offers no call.
    case hidden
    /// Calls the person.
    case call
    /// Takes the call `callID` of the person, which rings here. That can wait for the chat connection.
    case accept(callID: UUID, canAccept: Bool)
    /// The user pressed it, and it is still being found out how to reach the person.
    case placing
    /// Another call rings or runs, or is being placed.
    case blocked
    /// Opens the controls of the call with the person.
    case controls

    /// `call` is the one with the chat's person that rings or runs here.
    init(call: Call?, isPlacing: Bool, isBlocked: Bool, canCall: Bool, canAccept: Bool) {
        if let call, CallStatus(call)?.hasControls == true {
            self = .controls
        } else if isPlacing {
            self = .placing
        } else if let call {
            self = .accept(callID: call.id, canAccept: canAccept)
        } else if !canCall {
            self = .hidden
        } else {
            self = isBlocked ? .blocked : .call
        }
    }

    /// The waiting call that a press answers.
    var waitingCallID: UUID? {
        if case let .accept(callID, _) = self { callID } else { nil }
    }

    var isEnabled: Bool {
        switch self {
        case .call, .controls: true
        case let .accept(_, canAccept): canAccept
        case .hidden, .placing, .blocked: false
        }
    }

    /// What the button does, or why it does nothing now.
    var tooltip: String {
        switch self {
        case .blocked: "You can be on one call at a time"
        case .accept(_, canAccept: false): IncomingCallContent.reconnecting
        case .hidden, .call, .accept, .placing, .controls: label
        }
    }

    var label: String {
        switch self {
        case .hidden, .call, .blocked: "Call"
        case .placing: "Calling…"
        case .accept: "Accept Call"
        case .controls: "Call Controls"
        }
    }
}

extension AppEnvironment {
    func callButtonState(jidString: String, accountID: UUID) -> CallButtonState {
        let call = callService.currentCall(with: jidString, accountID: accountID)
        return CallButtonState(
            call: call,
            isPlacing: callService.isPlacing(to: jidString, accountID: accountID),
            isBlocked: callService.isOnCall(besides: jidString, accountID: accountID),
            canCall: callService.canCall(jidString, accountID: accountID),
            canAccept: call.map(callService.canAccept) ?? false
        )
    }
}
