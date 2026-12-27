import CoreAudio
import DuckoCore

enum AudioDirection: CaseIterable {
    case input
    case output
}

struct AudioDeviceInfo: Hashable {
    var id: AudioDeviceID
    /// Survives a reconnect and a restart, unlike `id`.
    var uid: String
    var name: String
    var transport: UInt32
    var sampleRate: Double
    var hasInput: Bool
    var hasOutput: Bool

    /// Voice processing builds an aggregate of its own and refuses to run on another one.
    func isUsable(for direction: AudioDirection) -> Bool {
        guard transport != kAudioDeviceTransportTypeAggregate else { return false }
        return switch direction {
        case .input: hasInput
        case .output: hasOutput
        }
    }
}

/// The devices the user chose, by UID. `nil` follows the system default.
struct AudioDeviceSelection: Equatable {
    var inputUID: String?
    var outputUID: String?
}

/// The devices a running unit uses.
struct AudioRoute: Equatable {
    var input: AudioDeviceInfo
    var output: AudioDeviceInfo

    /// Whether both use the same hardware, whatever sample rate it runs at now.
    func usesSameDevices(as other: AudioRoute) -> Bool {
        input.id == other.input.id && input.uid == other.input.uid
            && output.id == other.output.id && output.uid == other.output.uid
    }
}

/// The devices there are. Asking can take as long as every call into CoreAudio, so only `VoiceUnitKeeper` does.
protocol AudioDeviceDirectory: Sendable {
    func devices() -> [AudioDeviceInfo]
    func defaultDevice(_ direction: AudioDirection) -> AudioDeviceInfo?
    /// Calls `onChange` when a device appears or goes, a system default changes, or a device of `route` changes its
    /// sample rate or dies. Ends when the returned observation is released.
    func observeChanges(of route: AudioRoute?, onChange: @escaping @Sendable () -> Void) -> any AudioDeviceObservation
}

protocol AudioDeviceObservation: AnyObject, Sendable {}

extension AudioDeviceDirectory {
    /// The chosen devices. For one that is not there the system default stands in, or else any device that can be used.
    /// `devices` are all there are.
    func route(for selection: AudioDeviceSelection, among devices: [AudioDeviceInfo]) -> AudioRoute? {
        guard let input = device(.input, uid: selection.inputUID, in: devices),
              let output = device(.output, uid: selection.outputUID, in: devices) else { return nil }
        return AudioRoute(input: input, output: output)
    }

    private func device(_ direction: AudioDirection, uid: String?, in devices: [AudioDeviceInfo]) -> AudioDeviceInfo? {
        let usable = devices.filter { $0.isUsable(for: direction) }
        if let uid, let chosen = usable.first(where: { $0.uid == uid }) { return chosen }
        if let standard = defaultDevice(direction), let match = usable.first(where: { $0.id == standard.id }) { return match }
        return usable.first { $0.transport == kAudioDeviceTransportTypeBuiltIn } ?? usable.first
    }
}

/// Has no devices, for audio without hardware.
struct NoAudioDevices: AudioDeviceDirectory {
    private final class Observation: AudioDeviceObservation {}

    func devices() -> [AudioDeviceInfo] {
        []
    }

    func defaultDevice(_: AudioDirection) -> AudioDeviceInfo? {
        nil
    }

    func observeChanges(of _: AudioRoute?, onChange _: @escaping @Sendable () -> Void) -> any AudioDeviceObservation {
        Observation()
    }
}
