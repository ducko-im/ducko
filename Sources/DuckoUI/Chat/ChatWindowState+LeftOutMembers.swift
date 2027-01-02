import DuckoCore
import Foundation
import Logging

private let log = Logger(label: "im.ducko.ui.chatwindow")

/// Naming whom the room's last encrypted message left out, and reviewing their devices.
extension ChatWindowState {
    /// Whom the bar above the message field names, while the room is encrypted. Something held takes its place, since that
    /// asks about the same devices.
    var shownLeftOutDevices: LeftOutDevices? {
        guard isGroupchat, shownDeviceApproval == nil, let accountID = resolvedAccountID, let liveConversation,
              liveConversation.encryptionEnabled else { return nil }
        return environment.omemoService.leftOutDevices(inRoom: liveConversation.jid.description, accountID: accountID)
    }

    /// Whether there are devices to decide about that the review does not show yet.
    var offersLeftOutReview: Bool {
        shownLeftOutDevices?.people.contains { person in
            leftOutReview.map { !$0.covers(person) } ?? !person.undecidedDeviceIDs.isEmpty
        } ?? false
    }

    /// What the review shows, by owner. Nothing before the keys are read, when nobody knows who has none.
    var leftOutDeviceGroups: [DeviceApproval.Group] {
        guard let leftOutReview, leftOutReview.phase == .shown, let people = shownLeftOutDevices?.people else { return [] }
        return leftOutReview.people.compactMap { person in
            let undecided = people.first { $0.jid == person.jid }?.undecidedDeviceIDs ?? []
            let content = leftOutReview.content(of: person.jid, undecided: undecided)
            guard !content.rows.isEmpty || content.lacksUsableKeys else { return nil }
            return roomDeviceGroup(of: person.jid, rows: content.rows, lacksUsableKeys: content.lacksUsableKeys)
        }
    }

    /// The devices of `jid`, a room's member or the user, under their name. A member's address stands beside a name, since a
    /// member can choose any nickname, such as "Your Other Devices".
    func roomDeviceGroup(of jid: String, rows: [DeviceApproval.Row], lacksUsableKeys: Bool = false) -> DeviceApproval.Group {
        guard jid != ownJID else {
            return DeviceApproval.Group(id: jid, owner: "Your", heading: "Your Other Devices", rows: rows, lacksUsableKeys: lacksUsableKeys)
        }
        let name = memberName(jid)
        return DeviceApproval.Group(
            id: jid, owner: "\(name)'s", heading: name, address: name == jid ? nil : jid, rows: rows, lacksUsableKeys: lacksUsableKeys
        )
    }

    /// Reads the keys of the undecided devices and shows them to decide about.
    func reviewLeftOutDevices() async {
        guard leftOutReview?.phase != .loading, let accountID = resolvedAccountID, let conversation, let shownLeftOutDevices else { return }
        let review = LeftOutReview(of: shownLeftOutDevices)
        leftOutReview = review
        do {
            let devices = try await environment.omemoService.undecidedDevicesLeftOut(inRoom: conversation.jid.description, accountID: accountID)
            guard leftOutReview?.id == review.id else { return }
            leftOutReview?.show(devices)
            endFinishedLeftOutReview()
        } catch {
            log.warning("The devices left out of a room message could not be read")
            log.debug("Reading the devices left out of a room message failed with: \(error)")
            guard leftOutReview?.id == review.id else { return }
            leftOutReview?.fail()
        }
    }

    /// Ends the review once nothing is left to decide. Those without any device can still be named then.
    func endFinishedLeftOutReview() {
        guard shownLeftOutDevices?.people.contains(where: { !$0.undecidedDeviceIDs.isEmpty }) != true else { return }
        leftOutReview = nil
    }

    /// Hides the notice until someone else is left out.
    func dismissLeftOutDevices() {
        guard let accountID = resolvedAccountID, let conversation else { return }
        leftOutReview = nil
        environment.omemoService.dismissLeftOutDevices(inRoom: conversation.jid.description, accountID: accountID)
    }
}
