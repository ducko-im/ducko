import DuckoCore
import SwiftUI

/// The microphones and speakers of a call's audio menu.
struct CallDevicePickers: View {
    @Environment(AppEnvironment.self) private var environment
    let devices: CallAudioDevices?

    var body: some View {
        let calls = environment.callService
        CallDevicePicker(
            title: "Microphone", devices: devices?.microphones ?? [], missingTitle: "Chosen Microphone (Not Connected)",
            selection: Binding(get: { calls.microphoneID }, set: { calls.chooseMicrophone($0) })
        )
        .pickerStyle(.inline)
        CallDevicePicker(
            title: "Speaker", devices: devices?.speakers ?? [], missingTitle: "Chosen Speaker (Not Connected)",
            selection: Binding(get: { calls.speakerID }, set: { calls.chooseSpeaker($0) })
        )
        .pickerStyle(.inline)
    }
}

/// The cameras, in the menu beside the camera button and in the preview. A camera that is on switches at once.
struct CameraPicker: View {
    @Environment(AppEnvironment.self) private var environment
    let devices: CallCameraDevices?

    var body: some View {
        let calls = environment.callService
        CallDevicePicker(
            title: "Camera", devices: devices?.cameras ?? [], missingTitle: "Chosen Camera (Not Connected)",
            selection: Binding(get: { calls.cameraID }, set: { calls.chooseCamera($0) })
        )
    }
}

/// The devices of one kind. The check marks what the user chose, not the device in use, since switching to another one can
/// take some seconds.
private struct CallDevicePicker<Device: CallDevice>: View {
    let title: String
    let devices: [Device]
    let missingTitle: String
    let selection: Binding<String?>

    var body: some View {
        Picker(title, selection: selection) {
            ForEach(CallDeviceChoice.choices(among: devices, chosen: selection.wrappedValue, missingTitle: missingTitle)) { choice in
                Text(choice.title)
                    .tag(choice.id)
                    .selectionDisabled(!choice.isConnected)
            }
        }
    }
}
