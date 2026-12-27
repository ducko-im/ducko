import DuckoCore
import Foundation

/// What the panel for an incoming call shows: the call that rings here, and what the user has to be asked or told once
/// they accepted it. The user can be in another app, so all of that stays in the panel.
@MainActor @Observable
public final class IncomingCallModel {
    /// Why accepting a call did not work.
    private struct Obstacle {
        enum Kind {
            /// The call goes on ringing, and accepting can be tried again.
            case problem(String)
            case directConnection
            /// The call is over.
            case microphone
        }

        let kind: Kind
        let callID: UUID
        let caller: CallPartner
    }

    private let calls: CallService
    private let environment: AppEnvironment
    private var obstacle: Obstacle?

    public init(environment: AppEnvironment) {
        self.environment = environment
        self.calls = environment.callService
    }

    /// Nil while there is nothing to show. A question about a call goes with the call.
    public var content: IncomingCallContent? {
        guard let call = calls.ringingCall else {
            guard let obstacle, case .microphone = obstacle.kind else { return nil }
            return IncomingCallContent(callID: obstacle.callID, caller: obstacle.caller, kind: .microphoneNotAllowed)
        }
        let caller = environment.callPartner(of: call)
        let ringing = IncomingCallContent.Kind.ringing(title: call.title, problem: nil, canAccept: calls.canAccept(call))
        guard let obstacle, obstacle.callID == call.id else {
            return IncomingCallContent(callID: call.id, caller: caller, kind: ringing)
        }
        let kind: IncomingCallContent.Kind = switch obstacle.kind {
        case let .problem(problem): .ringing(title: call.title, problem: problem, canAccept: calls.canAccept(call))
        case .directConnection: .directConnection
        case .microphone: ringing
        }
        return IncomingCallContent(callID: call.id, caller: caller, kind: kind)
    }

    /// Accepts the call `callID`, the one the panel showed when the user pressed the button.
    func accept(_ callID: UUID, allowsDirectConnection: Bool = false) async {
        guard let call = calls.call(callID) else { return }
        let caller = environment.callPartner(of: call)
        obstacle = nil
        do {
            try await calls.accept(call.id, allowsDirectConnection: allowsDirectConnection)
        } catch CallError.directConnectionNeedsConsent {
            obstacle = Obstacle(kind: .directConnection, callID: call.id, caller: caller)
        } catch CallError.microphoneNotAllowed {
            obstacle = Obstacle(kind: .microphone, callID: call.id, caller: caller)
        } catch CallError.notRinging {
            // The caller gave up, or another device took the call, which its row in the chat tells.
        } catch {
            obstacle = Obstacle(kind: .problem(error.localizedDescription), callID: call.id, caller: caller)
        }
    }

    func decline(_ callID: UUID) {
        try? calls.decline(callID)
    }

    /// Takes back what the user was asked or told. A call that still rings goes on ringing.
    func dismissObstacle() {
        obstacle = nil
    }
}

/// What the panel for an incoming call shows, as a value.
public struct IncomingCallContent: Equatable, Sendable {
    enum Kind: Equatable {
        case ringing(title: String, problem: String?, canAccept: Bool)
        /// Whether the caller, who is not in the contact list, may learn the user's address.
        case directConnection
        case microphoneNotAllowed
    }

    /// Why a call cannot be accepted while the chat connection is away.
    static let reconnecting = "Ducko is reconnecting…"

    public let callID: UUID
    let caller: CallPartner
    let kind: Kind

    /// Whether the call is to be heard. Someone who accepted it and is asked or told something has noticed it.
    public var isAudible: Bool {
        if case .ringing(_, nil, _) = kind { true } else { false }
    }

    /// What VoiceOver hears when the panel begins to show this, since the panel does not take the keyboard.
    public var announcement: String {
        switch kind {
        case .ringing(_, nil, _): "\(caller.name) is calling"
        case let .ringing(_, problem?, _): problem
        case .directConnection: DirectConnectionQuestion.title(address: caller.address) + " " + DirectConnectionQuestion.message
        case .microphoneNotAllowed: MicrophoneNotAllowed.title + ". " + MicrophoneNotAllowed.message
        }
    }
}
