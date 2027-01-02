import DuckoCore
import Foundation

/// The user's review of the devices a room's message left out. It starts with reading the keys they decide about.
struct LeftOutReview: Identifiable {
    enum Phase {
        case loading
        /// A list or a key could not be read.
        case failed
        case shown
    }

    /// Tells this review from a later one in the same tab.
    let id = UUID()
    /// Those left out with an undecided device when the review started.
    let people: [LeftOutDevices.Person]
    private(set) var phase = Phase.loading
    private(set) var rows: [DeviceApproval.Row] = []
    /// Whether a message went out to the room since the review was shown.
    private var precedesMessage = false

    init(of leftOut: LeftOutDevices) {
        self.people = leftOut.people.filter { !$0.undecidedDeviceIDs.isEmpty }
    }

    /// Shows a row for each of `devices`. One that the review asked about and that is not among them has no usable key.
    mutating func show(_ devices: [OMEMODeviceInfo]) {
        rows = devices.map { DeviceApproval.Row(device: $0) }
        phase = .shown
    }

    mutating func fail() {
        phase = .failed
    }

    mutating func noteMessageSent() {
        precedesMessage = phase == .shown
    }

    mutating func noteDecision(_ isApproved: Bool, aboutDevice deviceID: UInt32, of jid: String) {
        _ = rows.noteDecision(isApproved, aboutDevice: deviceID, of: jid)
    }

    mutating func noteFailure(_ problem: String, of device: OMEMODeviceInfo) {
        rows.noteFailure(problem, of: device)
    }

    private func row(of deviceID: UInt32, ownedBy jid: String) -> DeviceApproval.Row? {
        rows.first { $0.device.peerJID == jid && $0.device.deviceID == deviceID }
    }

    /// Whether the review shows what there is to decide about each of `person`'s undecided devices. It does not for a device
    /// that came up since, nor for one that lost its decision, as with a changed key. One that had no usable key can have got
    /// one by the time a later message leaves it out again.
    func covers(_ person: LeftOutDevices.Person) -> Bool {
        guard phase == .shown else { return person.undecidedDeviceIDs.isEmpty }
        let asked = people.first { $0.jid == person.jid }?.undecidedDeviceIDs ?? []
        return person.undecidedDeviceIDs.allSatisfy { deviceID in
            guard asked.contains(deviceID) else { return false }
            return row(of: deviceID, ownedBy: person.jid).map { $0.isApproved == nil } ?? !precedesMessage
        }
    }

    /// The rows of `jid`, whose devices `undecided` are still left out: those and the ones decided since the review was
    /// shown. The line about unusable keys waits until only the devices without one are left.
    func content(of jid: String, undecided: [UInt32]) -> (rows: [DeviceApproval.Row], lacksUsableKeys: Bool) {
        let shown = rows.filter { $0.device.peerJID == jid && ($0.isApproved != nil || undecided.contains($0.device.deviceID)) }
        let asked = people.first { $0.jid == jid }?.undecidedDeviceIDs ?? []
        let hasDeviceWithoutKey = asked.contains { undecided.contains($0) && row(of: $0, ownedBy: jid) == nil }
        return (shown, hasDeviceWithoutKey && shown.allSatisfy { $0.isApproved != nil })
    }
}
