import DuckoCore
import Foundation

extension ChatWindowState {
    var callButtonState: CallButtonState {
        guard let accountID = resolvedAccountID, conversation?.isDirectChat == true else { return .hidden }
        return environment.callButtonState(jidString: jidString, accountID: accountID)
    }

    /// Whom and which of their devices `refreshCallSupport()` asks. Tabs share the view that asks, so the person counts too.
    var callSupportKey: [String] {
        [accountID?.uuidString ?? "", jidString] + contactOnlineResources
    }

    func refreshCallSupport() async {
        guard let accountID = resolvedAccountID, conversation?.isDirectChat == true else { return }
        await environment.callService.refreshCallSupport(forJIDString: jidString, accountID: accountID)
    }

    /// Calls the chat's person, or takes the call `callID` of theirs that waits here, or any that does without it. A question
    /// in the way of it is asked by the chat window, and any other failure shows over the composer.
    public func placeCall(answering callID: UUID? = nil, allowsDirectConnection: Bool = false) async {
        guard let accountID = resolvedAccountID, !environment.callService.isPlacing(to: jidString, accountID: accountID) else { return }
        callQuestion = nil
        lastSendError = nil
        // An answer to the question below is about this call, even when it is gone by then.
        let callID = callID ?? environment.callService.waitingCall(of: jidString, accountID: accountID)?.id
        do {
            try await environment.callService.startCall(
                with: jidString, accountID: accountID, answering: callID, allowsDirectConnection: allowsDirectConnection
            )
            // The call's row is the newest message, and its controls are in it.
            answerNewMessages()
        } catch CallError.directConnectionNeedsConsent {
            callQuestion = .directConnection(answering: callID)
        } catch CallError.microphoneNotAllowed {
            callQuestion = .microphone
        } catch {
            lastSendError = error.localizedDescription
        }
    }
}
