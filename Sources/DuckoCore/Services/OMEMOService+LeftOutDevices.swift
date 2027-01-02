import DuckoXMPP
import Foundation

/// Whom a room's last encrypted message left out, which its chat shows until the user decided about their devices or
/// dismissed it.
public extension OMEMOService {
    /// Whom a message to a room left out, and the user's decisions since.
    internal struct LeftOutRecord {
        private let reported: LeftOutDevices
        /// By the device's owner and ID, whether the user approved it.
        private var decisions: [String: [UInt32: Bool]] = [:]
        /// Those the notice named when the user dismissed it. It stays away until someone else is left out.
        private(set) var dismissedJIDs: Set<String>

        /// Those a later message's notice still counts as dismissed. Someone the user has decided about since is not among
        /// them, so a further new device of theirs is named again.
        var stillDismissedJIDs: Set<String> {
            dismissedJIDs.intersection(leftOut.people.map(\.jid))
        }

        init(_ reported: LeftOutDevices, dismissedJIDs: Set<String>) {
            self.reported = reported
            self.dismissedJIDs = dismissedJIDs
        }

        /// Those reported, without the devices decided about since. Someone who has no undecided device after a decision is
        /// not left out any more.
        var leftOut: LeftOutDevices {
            LeftOutDevices(people: reported.people.compactMap { person in
                guard let decided = decisions[person.jid] else { return person }
                let undecided = person.undecidedDeviceIDs.filter { decided[$0] == nil }
                guard !undecided.isEmpty else { return nil }
                return LeftOutDevices.Person(
                    jid: person.jid, undecidedDeviceIDs: undecided, hasApprovedDevice: person.hasApprovedDevice || decided.values.contains(true)
                )
            })
        }

        mutating func noteDecision(_ isApproved: Bool, aboutDevice deviceID: UInt32, of jid: String) {
            decisions[jid, default: [:]][deviceID] = isApproved
        }

        func hasDecision(aboutDevice deviceID: UInt32, of jid: String) -> Bool {
            decisions[jid]?[deviceID] != nil
        }

        mutating func dismiss() {
            dismissedJIDs = Set(leftOut.people.map(\.jid))
        }
    }

    /// Whom the last encrypted message to the room left out, as its chat shows them, or nil when that is nobody or the user
    /// dismissed the notice and nobody else was left out since.
    func leftOutDevices(inRoom roomJID: String, accountID: UUID) -> LeftOutDevices? {
        guard let record = leftOutRecords[accountID]?[roomJID] else { return nil }
        let leftOut = record.leftOut
        return leftOut.people.contains { !record.dismissedJIDs.contains($0.jid) } ? leftOut : nil
    }

    func dismissLeftOutDevices(inRoom roomJID: String, accountID: UUID) {
        leftOutRecords[accountID]?[roomJID]?.dismiss()
    }

    /// The undecided devices of those the room's last message left out, with the keys the user decides about. A device that
    /// publishes no usable key is not among them. Throws as `undecidedDevices(of:accountID:)` does.
    func undecidedDevicesLeftOut(inRoom roomJID: String, accountID: UUID) async throws -> [OMEMODeviceInfo] {
        await dropDecidedDevices(inRoom: roomJID, accountID: accountID)
        let owners = undecidedPeople(inRoom: roomJID, accountID: accountID).compactMap { BareJID.parse($0.jid) }
        guard !owners.isEmpty else { return [] }
        return try await undecidedDevices(of: owners, accountID: accountID).devices
    }

    /// Takes over whom an encrypted message to `conversation` left out, in place of an earlier one's. A chat with one
    /// contact asks about the devices before it sends, so only a room's are kept.
    internal func noteDevicesLeftOut(_ leftOut: LeftOutDevices, in conversation: Conversation) async {
        guard conversation.type == .groupchat, let accountID = conversation.accountID else { return }
        let roomJID = conversation.jid.description
        let dismissed = leftOutRecords[accountID]?[roomJID]?.stillDismissedJIDs ?? []
        leftOutRecords[accountID, default: [:]][roomJID] = LeftOutRecord(leftOut, dismissedJIDs: dismissed)
        // The user can have decided while the message was on its way.
        await dropDecidedDevices(inRoom: roomJID, accountID: accountID)
    }

    /// Takes a device with a stored decision out of what every room of the account shows.
    internal func noteDecisionAboutLeftOut(accountID: UUID, peerJID: String, deviceID: UInt32, isApproved: Bool) {
        for roomJID in (leftOutRecords[accountID] ?? [:]).keys {
            leftOutRecords[accountID]?[roomJID]?.noteDecision(isApproved, aboutDevice: deviceID, of: peerJID)
        }
    }

    /// Forgets whom the messages of a deleted account left out.
    internal func forgetLeftOutDevices(accountID: UUID) {
        leftOutRecords.removeValue(forKey: accountID)
    }

    private func undecidedPeople(inRoom roomJID: String, accountID: UUID) -> [LeftOutDevices.Person] {
        (leftOutRecords[accountID]?[roomJID]?.leftOut.people ?? []).filter { !$0.undecidedDeviceIDs.isEmpty }
    }

    /// Takes out the devices that are decided by now although nobody reported it here, as by `ducko`. Goes by the stored
    /// decisions alone, since it follows every message to the room.
    private func dropDecidedDevices(inRoom roomJID: String, accountID: UUID) async {
        for person in undecidedPeople(inRoom: roomJID, accountID: accountID) {
            guard let jid = BareJID.parse(person.jid) else { continue }
            let devices = await trust(inDevices: person.undecidedDeviceIDs, of: jid, accountID: accountID)
            let tofu = trustOnFirstUse()
            for (deviceID, trust) in devices {
                // A decision reported while the rows were read is newer.
                guard let isApproved = trust.decision(trustOnFirstUse: tofu),
                      leftOutRecords[accountID]?[roomJID]?.hasDecision(aboutDevice: deviceID, of: person.jid) == false else { continue }
                leftOutRecords[accountID]?[roomJID]?.noteDecision(isApproved, aboutDevice: deviceID, of: person.jid)
            }
        }
    }
}
