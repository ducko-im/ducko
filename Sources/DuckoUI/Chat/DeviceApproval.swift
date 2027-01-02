import DuckoCore
import Foundation

/// What a chat holds until the user has decided which devices may read it. It only waits for decisions and never reads the
/// devices again, because the action it repeats does.
struct DeviceApproval: Identifiable {
    /// What is carried out once the user has decided.
    enum Action {
        /// Sending what the composer holds by then: its text, its queued files and its reply.
        case composer
        /// Saving the edit that `session` names, with the text it holds by then.
        case edit(of: ChatMessage, session: UUID)
        case reaction(String, on: ChatMessage, acceptsUnencrypted: Bool)
        case retraction(of: ChatMessage)
        /// Uploading a failed file again.
        case upload(id: UUID)

        /// The message the action changes, as it was when the user asked for the change.
        var changedMessage: ChatMessage? {
            switch self {
            case let .edit(message, _), let .reaction(_, message, _), let .retraction(message): message
            case .composer, .upload: nil
            }
        }
    }

    /// A device the user decides about, and what they decided.
    struct Row: Identifiable {
        /// With the fingerprint the row shows, which a decision is about.
        var device: OMEMODeviceInfo
        /// Nil before the user has decided.
        var isApproved: Bool?
        /// Why the last decision could not be stored.
        var problem: String?

        var id: OMEMODeviceInfo.ID {
            device.id
        }
    }

    /// The rows of one owner.
    struct Group: Identifiable {
        /// The owner's address.
        let id: String
        /// The owner in front of one of their devices, such as "Lena's" or "Your".
        let owner: String
        /// Nil where the bar's message already says whose devices these are.
        let heading: String?
        /// The address of a room's member whose heading is a name, which they can choose themselves.
        var address: String?
        let rows: [Row]
        /// Whether the owner has devices that nobody can decide about, since they publish no usable key.
        var lacksUsableKeys = false

        /// The device of `row` with its owner, as VoiceOver names it.
        func accessibilityName(of row: Row) -> String {
            let name = "\(owner) Device \(String(row.device.deviceID))"
            return address.map { "\(name), \($0)" } ?? name
        }
    }

    /// Tells this hold from a later one in the same tab.
    let id = UUID()
    let action: Action
    /// The action's place among those of the tab.
    let actionNumber: Int
    /// The contact's address, or nil in a room.
    let contactJID: String?
    let ownJID: String
    /// Whether none of the contact's devices had a decision yet.
    let isFirstDecision: Bool
    /// Whether a device of someone the action is for, or of an owner in `rows`, was decided about while the action was
    /// on its way, so what refused it can be out of date.
    let isOutdated: Bool
    private(set) var rows: [Row]
    /// Whether the contact, or a room's member, had an approved device when the action was refused.
    private let hadApprovedDevice: Bool
    /// The addresses whose approved device lets the action out.
    private let readerJIDs: Set<String>
    /// The devices without a row that were approved since and let the action out.
    private var otherApprovedDevices: Set<DeviceAddress> = []

    private struct DeviceAddress: Hashable {
        let jid: String
        let deviceID: UInt32
    }

    init(_ action: Action, number: Int, for undecided: UndecidedDevices, contactJID: String?, ownJID: String, isOutdated: Bool) {
        self.action = action
        self.actionNumber = number
        self.contactJID = contactJID
        self.ownJID = ownJID
        self.isFirstDecision = undecided.isFirstDecision
        self.isOutdated = isOutdated
        self.rows = undecided.devices.map { Row(device: $0) }
        self.hadApprovedDevice = undecided.hasApprovedDevice
        self.readerJIDs = undecided.readerJIDs
    }

    // MARK: - Decisions

    var undecidedRows: [Row] {
        rows.filter { $0.isApproved == nil }
    }

    var hasApprovedDevice: Bool {
        hadApprovedDevice || !otherApprovedDevices.isEmpty || rows.contains { $0.isApproved == true && readerJIDs.contains($0.device.peerJID) }
    }

    /// Whether the user has decided about every device and someone can read the action.
    var isDecided: Bool {
        undecidedRows.isEmpty && hasApprovedDevice
    }

    var isReady: Bool {
        isDecided || isOutdated
    }

    /// Takes over the stored decision about `jid`'s device.
    mutating func noteDecision(_ isApproved: Bool, aboutDevice deviceID: UInt32, of jid: String) {
        if rows.noteDecision(isApproved, aboutDevice: deviceID, of: jid) { return }
        if isApproved, readerJIDs.contains(jid) {
            otherApprovedDevices.insert(DeviceAddress(jid: jid, deviceID: deviceID))
        } else {
            otherApprovedDevices.remove(DeviceAddress(jid: jid, deviceID: deviceID))
        }
    }

    mutating func noteFailure(_ problem: String, of device: OMEMODeviceInfo) {
        rows.noteFailure(problem, of: device)
    }

    // MARK: - Texts

    /// Whether the action sends something of its own, rather than changing a message.
    var sendsMessage: Bool {
        switch action {
        case .composer, .upload: true
        case .edit, .reaction, .retraction: false
        }
    }

    /// Whether the same decision about all of `rows` sends the message.
    private func sends(deciding isApproved: Bool, about rows: [Row]) -> Bool {
        guard sendsMessage else { return false }
        var decided = self
        for row in rows {
            decided.noteDecision(isApproved, aboutDevice: row.device.deviceID, of: row.device.peerJID)
        }
        return decided.isDecided
    }

    /// The titles of the buttons beside `row`'s device, which say when that decision is the last one the message waits for.
    /// With several devices, the titles change with the decisions about the others.
    func titles(of row: Row) -> DeviceDecisionRow.Titles {
        var titles = DeviceDecisionRow.Titles()
        if sends(deciding: true, about: [row]) { titles.trust = "Trust and Send" }
        if sends(deciding: false, about: [row]) { titles.refuse = "Don't Trust, Send" }
        if rows.count == 1 {
            titles.longest = nil
        } else if sendsMessage {
            titles.longest = ("Trust and Send", "Don't Trust, Send")
        }
        return titles
    }

    /// The title of the button that approves all devices without a decision.
    var approveAllTitle: String {
        let title = undecidedRows.count == rows.count ? "Trust All" : "Trust Rest"
        return sends(deciding: true, about: undecidedRows) ? "\(title) and Send" : title
    }

    func message(contactName: String) -> String {
        guard !undecidedRows.isEmpty || hasApprovedDevice else {
            return contactJID == nil ? "Not sent: you trust none of the members' devices." : "Not sent: you trust none of \(contactName)'s devices."
        }
        guard contactJID != nil else { return "Not sent yet: choose whose devices may read your messages here." }
        // Once all are decided, the text stays as it was until the bar goes.
        let asked = undecidedRows.isEmpty ? rows : undecidedRows
        let others = asked.filter { $0.device.peerJID != ownJID }
        if others.isEmpty {
            return "Not sent yet: you have \(Self.newDevices(asked.count))."
        }
        return isFirstDecision
            ? "Not sent yet: choose which of \(contactName)'s devices may read your messages."
            : "Not sent yet: \(contactName) has \(Self.newDevices(others.count))."
    }

    private static func newDevices(_ count: Int) -> String {
        count == 1 ? "a new device" : "new devices"
    }
}

extension [DeviceApproval.Row] {
    /// Takes over the stored decision about `jid`'s device. Returns false when it has no row.
    mutating func noteDecision(_ isApproved: Bool, aboutDevice deviceID: UInt32, of jid: String) -> Bool {
        guard let index = firstIndex(where: { $0.device.peerJID == jid && $0.device.deviceID == deviceID }) else { return false }
        self[index].isApproved = isApproved
        self[index].problem = nil
        return true
    }

    /// Shows in the device's row why the decision about it failed, and the key `device` has by now. An earlier decision was
    /// about the key shown before, so it does not stand for another one.
    mutating func noteFailure(_ problem: String, of device: OMEMODeviceInfo) {
        guard let index = firstIndex(where: { $0.id == device.id }) else { return }
        if OMEMODeviceInfo.formatFingerprint(self[index].device.fingerprint) != OMEMODeviceInfo.formatFingerprint(device.fingerprint) {
            self[index].isApproved = nil
        }
        self[index].device = device
        self[index].problem = problem
    }
}
