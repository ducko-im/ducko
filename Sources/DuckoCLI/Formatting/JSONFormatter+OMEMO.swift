import DuckoCore
import DuckoXMPP
import Foundation

/// The records about OMEMO devices and the keys they are known by.
extension JSONFormatter {
    /// The dropped devices are a list of records rather than one string, so JSON consumers need not split a
    /// `<jid>/<deviceID>` format.
    func formatOMEMORecipientsPartial(
        conversation: BareJID, dropped: [DroppedOMEMORecipient], account: String
    ) -> String {
        let envelope = DroppedDevicesJSON(
            type: "omemo_recipients_partial",
            conversation: conversation.description,
            dropped: dropped.map {
                DroppedDevicesJSON.Device(jid: $0.jid.description, deviceID: "\($0.deviceID)")
            },
            droppedCount: dropped.count,
            account: account
        )
        return encode(envelope)
    }

    /// One entry in `dropped` for each device, and one without a `device_id` for someone who has none.
    func formatDevicesLeftOut(_ leftOut: LeftOutDevices, in conversation: Conversation, suggestsTrusting: Bool, accountID: UUID) -> String {
        let dropped = leftOut.people.flatMap { person in
            person.undecidedDeviceIDs.isEmpty
                ? [DroppedDevicesJSON.Device(jid: person.jid, deviceID: nil)]
                : person.undecidedDeviceIDs.map { DroppedDevicesJSON.Device(jid: person.jid, deviceID: "\($0)") }
        }
        return encode(DroppedDevicesJSON(
            type: "omemo_devices_left_out", conversation: conversation.jid.description, dropped: dropped, droppedCount: dropped.count,
            account: accountID.uuidString
        ))
    }

    func formatOMEMOFingerprint(_ fingerprint: String) -> String {
        encode(["type": "omemo_fingerprint", "fingerprint": fingerprint, "display_fingerprint": OMEMODeviceInfo.formatFingerprint(fingerprint)])
    }

    func formatOMEMODevice(_ device: OMEMODeviceInfo) -> String {
        encode(OMEMODeviceOutput(device: device))
    }

    func formatOMEMOTrustChange(jid: String, deviceID: UInt32, trustLevel: OMEMOTrustLevel, fingerprint: String?) -> String {
        var dict = [
            "type": "omemo_trust",
            "jid": jid,
            "device_id": "\(deviceID)",
            "trust": trustLevel.rawValue
        ]
        dict["fingerprint"] = fingerprint
        dict["display_fingerprint"] = fingerprint.map(OMEMODeviceInfo.formatFingerprint)
        return encode(dict)
    }

    func formatOMEMOSessionReset(_ report: OMEMOSessionResetReport) -> String {
        encode(OMEMOSessionResetOutput(report: report))
    }
}

/// Synthesized `Encodable` references each stored property in
/// `encode(to:)`, but Periphery's analyzer still flags them as
/// assign-only. Suppress per-property rather than write a manual
/// `encode(to:)` like `ProfileJSON`'s.
private struct DroppedDevicesJSON: Encodable {
    // periphery:ignore
    let type: String
    // periphery:ignore
    let conversation: String
    // periphery:ignore
    let dropped: [Device]
    // periphery:ignore
    let droppedCount: Int
    // periphery:ignore
    let account: String

    private enum CodingKeys: String, CodingKey {
        case type, conversation, dropped, account
        case droppedCount = "dropped_count"
    }

    struct Device: Encodable {
        // periphery:ignore
        let jid: String
        // periphery:ignore
        let deviceID: String?

        private enum CodingKeys: String, CodingKey {
            case jid
            case deviceID = "device_id"
        }
    }
}

/// A device with its versions as a list, OMEMO 2 first, which is empty when no device list is known.
private struct OMEMODeviceOutput: Encodable {
    let device: OMEMODeviceInfo

    private enum CodingKeys: String, CodingKey {
        case type, jid, trust, fingerprint, versions
        case deviceID = "device_id"
        case displayFingerprint = "display_fingerprint"
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode("omemo_device", forKey: .type)
        try container.encode(device.peerJID, forKey: .jid)
        try container.encode("\(device.deviceID)", forKey: .deviceID)
        try container.encode(device.trustLevel.rawValue, forKey: .trust)
        if !device.fingerprint.isEmpty {
            try container.encode(device.fingerprint, forKey: .fingerprint)
            try container.encode(OMEMODeviceInfo.formatFingerprint(device.fingerprint), forKey: .displayFingerprint)
        }
        try container.encode(orderedOMEMOVersions(device.versions).map(\.rawValue), forKey: .versions)
    }
}

/// Each device's outcome with the raw and display fingerprints of a changed or refused key, so JSON consumers compare keys
/// without parsing text.
private struct OMEMOSessionResetOutput: Encodable {
    let report: OMEMOSessionResetReport

    private enum CodingKeys: String, CodingKey {
        case type, jid, devices
    }

    private enum DeviceKeys: String, CodingKey {
        case outcome, error
        case deviceID = "device_id"
        case needsTrusting = "needs_trusting"
        case previousFingerprint = "previous_fingerprint"
        case previousDisplayFingerprint = "previous_display_fingerprint"
        case newFingerprint = "new_fingerprint"
        case newDisplayFingerprint = "new_display_fingerprint"
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode("omemo_session_reset", forKey: .type)
        try container.encode(report.peerJID, forKey: .jid)
        var devices = container.nestedUnkeyedContainer(forKey: .devices)
        for device in report.devices {
            var entry = devices.nestedContainer(keyedBy: DeviceKeys.self)
            try entry.encode("\(device.deviceID)", forKey: .deviceID)
            switch device.outcome {
            case let .rebuilt(needsTrusting):
                try entry.encode("rebuilt", forKey: .outcome)
                try entry.encode(needsTrusting ? "true" : "false", forKey: .needsTrusting)
            case let .rebuiltKeyRefused(needsTrusting, newFingerprint):
                try entry.encode("rebuilt_key_refused", forKey: .outcome)
                try entry.encode(needsTrusting ? "true" : "false", forKey: .needsTrusting)
                try entry.encode(newFingerprint, forKey: .newFingerprint)
                try entry.encode(OMEMODeviceInfo.formatFingerprint(newFingerprint), forKey: .newDisplayFingerprint)
            case .discarded:
                try entry.encode("discarded", forKey: .outcome)
            case let .keyChanged(previousFingerprint, newFingerprint):
                try entry.encode("key_changed", forKey: .outcome)
                if !previousFingerprint.isEmpty {
                    try entry.encode(previousFingerprint, forKey: .previousFingerprint)
                    try entry.encode(OMEMODeviceInfo.formatFingerprint(previousFingerprint), forKey: .previousDisplayFingerprint)
                }
                try entry.encode(newFingerprint, forKey: .newFingerprint)
                try entry.encode(OMEMODeviceInfo.formatFingerprint(newFingerprint), forKey: .newDisplayFingerprint)
            case .noBundle:
                try entry.encode("no_bundle", forKey: .outcome)
            case .notListed:
                try entry.encode("not_listed", forKey: .outcome)
            case let .failed(reason):
                try entry.encode("failed", forKey: .outcome)
                try entry.encode(reason, forKey: .error)
            }
        }
    }
}
