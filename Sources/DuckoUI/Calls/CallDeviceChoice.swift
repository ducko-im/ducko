import DuckoCore

/// A microphone, speaker or camera that a call can use.
protocol CallDevice {
    var id: String { get }
    var name: String { get }
}

extension CallAudioDevice: CallDevice {}
extension CallCameraDevice: CallDevice {}

/// An entry in a call's menu of microphones, speakers or cameras.
struct CallDeviceChoice: Identifiable, Equatable {
    /// The device's id, or nil for the system's choice.
    let id: String?
    let title: String
    var isConnected = true

    /// The system's choice, then the devices that are there, then the chosen one when it is not among them. That one keeps
    /// its place in the menu, since a call goes back to a microphone or speaker once it is connected again, and takes such a
    /// camera the next time one is turned on.
    static func choices(among devices: [some CallDevice], chosen: String?, missingTitle: String) -> [CallDeviceChoice] {
        var choices = [CallDeviceChoice(id: nil, title: "System Default")] + devices.map { CallDeviceChoice(id: $0.id, title: $0.name) }
        if let chosen, !choices.contains(where: { $0.id == chosen }) {
            choices.append(CallDeviceChoice(id: chosen, title: missingTitle, isConnected: false))
        }
        return choices
    }
}
