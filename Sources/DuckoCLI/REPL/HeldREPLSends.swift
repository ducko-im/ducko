import DuckoCore
import DuckoXMPP
import Foundation

/// What waits in a session for the user's decisions about devices: at most one send for each chat, a change of a message
/// included. It goes out by itself once the user has decided about every device that was printed for it. It also holds the
/// keys the session printed, since an approval is for the key the user saw.
@MainActor
final class HeldREPLSends {
    /// Sends and returns what the command prints.
    typealias Send = @MainActor () async throws -> [String]
    /// Sends again in the chat as it is stored now, with the changed message as it is stored after what arrived before.
    typealias RepeatedSend = @MainActor (Conversation, ChatMessage?) async throws -> [String]

    private struct Row {
        /// With the fingerprint printed for it last and the user's decision since.
        var device: OMEMODeviceInfo
        var isDecided = false
    }

    private struct HeldSend {
        let chat: JID
        /// As stored when the send was held.
        let conversation: Conversation
        let changedMessage: ChatMessage?
        var rows: [Row]
        let send: RepeatedSend

        var isDecided: Bool {
            rows.allSatisfy(\.isDecided)
        }
    }

    private struct DeviceAddress: Hashable {
        let owner: String
        let deviceID: UInt32
    }

    /// In the order they were held.
    private var held: [HeldSend] = []
    /// The fingerprint printed last for each device that was printed with one.
    private var printedFingerprints: [DeviceAddress: String] = [:]

    nonisolated init() {}

    // MARK: - Sending

    /// Runs `send`, a command's send in `chat`, and returns what the command prints. When it is refused because the user
    /// has yet to decide about devices, it is held, and `repeated`, else `send` itself, sends it after the last decision.
    /// While something is held in the chat, `send` is neither run nor kept. `message` is the one it changes.
    func run(
        in chat: JID, changing message: ChatMessage? = nil, context: REPLContext, send: @escaping Send, repeated: RepeatedSend? = nil
    ) async -> [String] {
        if let waiting = held.first(where: { $0.chat == chat }) {
            return [context.formatter.formatError(CLIError.sendAlreadyHeld(chat.description))]
                + lines(listing: waiting.rows.map(\.device), in: chat, context: context)
        }
        do {
            return try await send()
        } catch {
            return await refuse(with: error, in: chat, changing: message, context: context, repeated: repeated ?? { _, _ in try await send() })
        }
    }

    /// Holds a send that `error` refused, when the user's decisions can let it out. Returns what is printed of the refusal.
    private func refuse(
        with error: any Error, in chat: JID, changing message: ChatMessage?, context: REPLContext, repeated: @escaping RepeatedSend
    ) async -> [String] {
        let listings = await omemoDevices(
            refusedWith: error, in: chat.bareJID, accountID: context.accountID, environment: context.environment
        )
        notePrinted(listings.flatMap(\.devices))
        var lines = [context.formatter.formatError(error)]
            + omemoDeviceLines(listings, in: chat.bareJID, accountID: context.accountID, formatter: context.formatter)
        guard case let ChatService.ChatServiceError.undecidedDevices(_, undecided) = error,
              let conversation = try? await storedConversation(of: chat, context: context) else { return lines }
        held.append(HeldSend(
            chat: chat, conversation: conversation, changedMessage: message, rows: undecided.devices.map { Row(device: $0) }, send: repeated
        ))
        lines.append(context.formatter.formatCommandResult(.sendHeld(jid: chat.description)))
        return lines
    }

    /// Drops what is held in `chat`, whose encryption was switched off. Returns the line that says so, or nothing when none
    /// was held.
    func dropForEncryptionOff(in chat: JID, context: REPLContext) -> [String] {
        guard let index = held.firstIndex(where: { $0.chat == chat }) else { return [] }
        held.remove(at: index)
        return [context.formatter.formatCommandResult(.heldSendDropped(jid: chat.description, reason: .encryptionOff))]
    }

    // MARK: - Printed Devices

    /// Takes over the fingerprints just printed for `devices`. One printed without a fingerprint keeps that printed before.
    func notePrinted(_ devices: [OMEMODeviceInfo]) {
        for device in devices where !device.fingerprint.isEmpty {
            notePrinted(
                device.fingerprint, trustLevel: device.trustLevel, for: DeviceAddress(owner: device.peerJID, deviceID: device.deviceID)
            )
        }
    }

    /// Takes over the changed keys `report` names, as `notePrinted(_:)` does those of a device list. The refused key of
    /// a `rebuiltKeyRefused` device is left out, since the device is still known by its earlier key.
    func notePrinted(_ report: OMEMOSessionResetReport) {
        for device in report.devices {
            guard case let .keyChanged(_, newFingerprint) = device.outcome else { continue }
            notePrinted(newFingerprint, trustLevel: .untrusted, for: DeviceAddress(owner: report.peerJID, deviceID: device.deviceID))
        }
    }

    /// Takes over the fingerprint just printed for a device, so an approval is for the key the user saw last. What is held
    /// needs a new decision about the device when this is another key than before.
    private func notePrinted(_ fingerprint: String, trustLevel: OMEMOTrustLevel, for address: DeviceAddress) {
        printedFingerprints[address] = fingerprint
        updateRows(of: address) { row in
            guard !OMEMOFingerprint.matches(row.device.fingerprint, fingerprint) else { return }
            row = Row(device: row.device.known(by: fingerprint, trustLevel: trustLevel))
        }
    }

    private func updateRows(of address: DeviceAddress, _ change: (inout Row) -> Void) {
        for sendIndex in held.indices {
            for rowIndex in held[sendIndex].rows.indices where held[sendIndex].rows[rowIndex].device.deviceID == address.deviceID
                && held[sendIndex].rows[rowIndex].device.peerJID == address.owner {
                change(&held[sendIndex].rows[rowIndex])
            }
        }
    }

    private func lines(listing devices: [OMEMODeviceInfo], in chat: JID, context: REPLContext) -> [String] {
        omemoDeviceLines(omemoDeviceListings(of: devices), in: chat.bareJID, accountID: context.accountID, formatter: context.formatter)
    }

    // MARK: - Deciding

    /// What the user decided about a device.
    enum Decision {
        case trust
        /// With the fingerprint the user compared.
        case verify(String)
        case refuse

        var trustLevel: OMEMOTrustLevel {
            switch self {
            case .trust: .trusted
            case .verify: .verified
            case .refuse: .untrusted
            }
        }
    }

    /// Stores `decision` about `jid`'s device and returns what is printed of that. Call `sendDecided` once it is printed.
    func decide(_ decision: Decision, about deviceID: UInt32, of jid: String, context: REPLContext) async -> [String] {
        await store(decision, about: deviceID, of: jid, in: BareJID.parse(jid).map(JID.bare), context: context)
    }

    /// Trusts the devices printed for what is held in `chat` that are still undecided, and no others. Returns what is
    /// printed of that, or nil when nothing is held there. Call `sendDecided` once it is printed.
    func trustPrintedDevices(in chat: JID, context: REPLContext) async -> [String]? {
        guard let waiting = held.first(where: { $0.chat == chat }) else { return nil }
        var lines: [String] = []
        for row in waiting.rows where !row.isDecided {
            lines += await store(.trust, about: row.device.deviceID, of: row.device.peerJID, in: chat, context: context)
        }
        return lines
    }

    /// Stores `decision`, a trust under the key printed last and a verification under the one the user typed. Returns the line
    /// for the change. When it fails, returns the error, and the device as it is known when that is by another key than the
    /// printed one, which then waits for a new decision.
    private func store(
        _ decision: Decision, about deviceID: UInt32, of jid: String, in chat: JID?, context: REPLContext
    ) async -> [String] {
        let (environment, accountID) = (context.environment, context.accountID)
        let address = DeviceAddress(owner: BareJID.parse(jid)?.description ?? jid, deviceID: deviceID)
        let shown = printedFingerprints[address]
        do {
            let approved: String?
            switch decision {
            case .trust:
                guard let shown else { throw CLIError.omemoFingerprintNotShown(deviceID: deviceID, jid: jid) }
                try await environment.omemoService.trustDevice(accountID: accountID, peerJID: jid, deviceID: deviceID, fingerprint: shown)
                approved = shown
            case let .verify(typed):
                // What the user typed is the key they compared, so it need not be the one printed.
                let compared = if let shown, OMEMODeviceInfo.isFingerprint(shown, typedAs: typed) {
                    shown
                } else {
                    try await omemoDevice(
                        jid: jid, deviceID: deviceID, withTypedFingerprint: typed, accountID: accountID, environment: environment
                    ).fingerprint
                }
                try await environment.omemoService.verifyDevice(accountID: accountID, peerJID: jid, deviceID: deviceID, fingerprint: compared)
                approved = compared
            case .refuse:
                try await environment.omemoService.untrustDevice(accountID: accountID, peerJID: jid, deviceID: deviceID)
                approved = nil
            }
            // The line for the change shows its key.
            if let approved { printedFingerprints[address] = approved }
            updateRows(of: address) {
                $0 = Row(device: $0.device.known(by: approved ?? $0.device.fingerprint, trustLevel: decision.trustLevel), isDecided: true)
            }
            return [context.formatter.formatOMEMOTrustChange(
                jid: jid, deviceID: deviceID, trustLevel: decision.trustLevel, fingerprint: approved
            )]
        } catch {
            let line = context.formatter.formatError(error)
            guard let chat, let shown,
                  let known = await environment.omemoService.deviceInfoList(for: address.owner, accountID: accountID)
                      .first(where: { $0.deviceID == deviceID }),
                  !known.fingerprint.isEmpty, !OMEMOFingerprint.matches(known.fingerprint, shown) else { return [line] }
            notePrinted([known])
            return [line] + lines(listing: [known], in: chat, context: context)
        }
    }

    // MARK: - Repeating

    /// Sends what is held whose devices the user has all decided about, and returns what that prints.
    func sendDecided(context: REPLContext) async -> [String] {
        var lines: [String] = []
        while let index = held.firstIndex(where: \.isDecided) {
            // Removed first, so it goes out at most once. The send's own rules then decide anew.
            lines += await sendAgain(held.remove(at: index), context: context)
        }
        return lines
    }

    private func sendAgain(_ ready: HeldSend, context: REPLContext) async -> [String] {
        do {
            let stored = try await context.environment.chatService.storedForHeldAction(
                changing: ready.changedMessage, in: ready.conversation, accountID: context.accountID
            )
            guard let stored else {
                return [context.formatter.formatCommandResult(.heldSendDropped(jid: ready.chat.description, reason: .encryptionOff))]
            }
            return try await ready.send(stored.conversation, stored.message ?? ready.changedMessage)
        } catch {
            return await refuse(with: error, in: ready.chat, changing: ready.changedMessage, context: context, repeated: ready.send)
        }
    }

    private func storedConversation(of chat: JID, context: REPLContext) async throws -> Conversation? {
        try await resolveConversation(jid: chat, environment: context.environment, accountID: context.accountID)
    }
}

private extension OMEMODeviceInfo {
    /// The same device under the key with the stored fingerprint `fingerprint`, at `trustLevel`.
    func known(by fingerprint: String, trustLevel: OMEMOTrustLevel) -> OMEMODeviceInfo {
        OMEMODeviceInfo(peerJID: peerJID, deviceID: deviceID, fingerprint: fingerprint, trustLevel: trustLevel, versions: versions)
    }
}
