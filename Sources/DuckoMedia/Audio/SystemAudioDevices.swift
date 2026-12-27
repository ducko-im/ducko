import CoreAudio
import Foundation
import os

/// The Mac's audio devices, read from CoreAudio.
struct SystemAudioDevices: AudioDeviceDirectory {
    /// Voice processing's own aggregate, which shows up in the list of the process that runs it.
    private static let voiceProcessingAggregatePrefix = "VPAUAggregateAudioDevice"

    func devices() -> [AudioDeviceInfo] {
        AudioObjectID(kAudioObjectSystemObject).ids(kAudioHardwarePropertyDevices).compactMap(info)
    }

    func defaultDevice(_ direction: AudioDirection) -> AudioDeviceInfo? {
        let selector = switch direction {
        case .input: kAudioHardwarePropertyDefaultInputDevice
        case .output: kAudioHardwarePropertyDefaultOutputDevice
        }
        let id: AudioDeviceID? = AudioObjectID(kAudioObjectSystemObject).value(selector)
        guard let id, id != kAudioObjectUnknown else { return nil }
        return info(id)
    }

    func observeChanges(of route: AudioRoute?, onChange: @escaping @Sendable () -> Void) -> any AudioDeviceObservation {
        SystemAudioDeviceObservation(route: route, onChange: onChange)
    }

    private func info(_ id: AudioDeviceID) -> AudioDeviceInfo? {
        guard let uid = id.string(kAudioDevicePropertyDeviceUID),
              !uid.hasPrefix(Self.voiceProcessingAggregatePrefix),
              (id.value(kAudioDevicePropertyIsHidden) ?? UInt32(0)) == 0 else { return nil }
        return AudioDeviceInfo(
            id: id,
            uid: uid,
            name: id.string(kAudioObjectPropertyName) ?? uid,
            transport: id.value(kAudioDevicePropertyTransportType) ?? kAudioDeviceTransportTypeUnknown,
            sampleRate: id.value(kAudioDevicePropertyNominalSampleRate) ?? 0,
            hasInput: !id.ids(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput).isEmpty,
            hasOutput: !id.ids(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeOutput).isEmpty
        )
    }
}

private final class SystemAudioDeviceObservation: AudioDeviceObservation {
    private struct Registration {
        var object: AudioObjectID
        var selector: AudioObjectPropertySelector
    }

    private let registrations: [Registration]
    private let token: UInt

    init(route: AudioRoute?, onChange: @escaping @Sendable () -> Void) {
        var wanted = [
            kAudioHardwarePropertyDevices,
            kAudioHardwarePropertyDefaultInputDevice,
            kAudioHardwarePropertyDefaultOutputDevice
        ].map { Registration(object: AudioObjectID(kAudioObjectSystemObject), selector: $0) }
        for id in Set([route?.input.id, route?.output.id].compactMap(\.self)) {
            wanted.append(Registration(object: id, selector: kAudioDevicePropertyNominalSampleRate))
            wanted.append(Registration(object: id, selector: kAudioDevicePropertyDeviceIsAlive))
        }
        let token = AudioListenerRegistry.add(onChange)
        self.token = token
        self.registrations = wanted.filter { registration in
            var address = AudioObjectPropertyAddress(registration.selector)
            return AudioObjectAddPropertyListener(
                registration.object, &address, audioListener, UnsafeMutableRawPointer(bitPattern: token)
            ) == noErr
        }
    }

    deinit {
        for registration in registrations {
            var address = AudioObjectPropertyAddress(registration.selector)
            AudioObjectRemovePropertyListener(
                registration.object, &address, audioListener, UnsafeMutableRawPointer(bitPattern: token)
            )
        }
        AudioListenerRegistry.remove(token)
    }
}

/// CoreAudio can still deliver a change while its listener is being removed. So the client data is a number to look up
/// here, never a pointer that may dangle.
private enum AudioListenerRegistry {
    private struct State {
        var lastToken: UInt = 0
        var handlers: [UInt: @Sendable () -> Void] = [:]
    }

    private static let state = OSAllocatedUnfairLock(initialState: State())

    static func add(_ handler: @escaping @Sendable () -> Void) -> UInt {
        state.withLock {
            $0.lastToken += 1
            $0.handlers[$0.lastToken] = handler
            return $0.lastToken
        }
    }

    static func remove(_ token: UInt) {
        state.withLock { $0.handlers[token] = nil }
    }

    static func notify(_ token: UInt) {
        state.withLock { $0.handlers[token] }?()
    }
}

private let audioListener: AudioObjectPropertyListenerProc = { _, _, _, clientData in
    AudioListenerRegistry.notify(UInt(bitPattern: clientData))
    return noErr
}

extension AudioObjectPropertyAddress {
    init(_ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) {
        self.init(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }
}

extension AudioObjectID {
    /// A property of a plain number type.
    func value<Value: BitwiseCopyable & Numeric>(
        _ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> Value? {
        var address = AudioObjectPropertyAddress(selector, scope: scope)
        var value = Value.zero
        var size = UInt32(MemoryLayout<Value>.size)
        guard AudioObjectGetPropertyData(self, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    func string(_ selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(self, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }

    func ids(
        _ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(selector, scope: scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(self, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: kAudioObjectUnknown, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(self, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }
}
