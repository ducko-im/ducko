import DuckoCore
import Foundation

/// Lists the open calls, or declines one.
func handleCallREPLCommand(_ arguments: String, context: REPLContext, declining: Bool) async {
    let lines = await declining ? [declineCallREPLLine(arguments, context: context)] : callsREPLLines(context: context)
    for line in lines {
        print(line)
    }
}

/// What `/calls` prints: the account's open calls, in the order they became known.
@MainActor
func callsREPLLines(context: REPLContext) -> [String] {
    let calls = context.environment.callService.calls.filter { $0.accountID == context.accountID }
    guard !calls.isEmpty else { return [context.formatter.formatEmptyResult(.calls(accountID: context.accountID))] }
    return calls.map(context.formatter.formatCall)
}

/// What `/decline-call [id]` prints. It declines the call with that id, or without one the newest that waits for an answer.
@MainActor
func declineCallREPLLine(_ callID: String, context: REPLContext) -> String {
    let service = context.environment.callService
    do {
        let calls = service.calls.filter { $0.accountID == context.accountID }
        let call = try callID.isEmpty ? newestWaitingCall(among: calls) : call(callID, among: calls)
        try service.decline(call.id)
        return context.formatter.formatCommandResult(.callDeclined(callID: call.callID, from: call.peerJIDString))
    } catch {
        return context.formatter.formatError(error)
    }
}

private func newestWaitingCall(among calls: [Call]) throws -> Call {
    guard let call = calls.last(where: \.isWaitingHere) else { throw CLIError.noIncomingCalls }
    return call
}

/// The caller chooses a call's id, so two callers can come with the same one.
private func call(_ callID: String, among calls: [Call]) throws -> Call {
    let named = calls.filter { $0.callID == callID }
    let incoming = named.filter { $0.direction == .incoming }
    guard let call = incoming.first else { throw named.isEmpty ? CLIError.callNotFound(callID) : CLIError.callPlacedElsewhere }
    guard incoming.count == 1 else { throw CLIError.ambiguousCall(callID) }
    return call
}
