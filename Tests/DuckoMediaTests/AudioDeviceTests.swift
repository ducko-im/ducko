import CWebRTCAudio
import Foundation
import os
import Testing
import WebRTC
@testable import DuckoMedia

struct AudioDeviceTests {
    @Test func `a connection takes over the audio device its factory was given and lets it go again`() throws {
        let device = SilentAudioDevice()

        try autoreleasepool {
            let connection = try #require(RTCPeerConnectionFactory(audioDevice: device).peerConnection(
                with: RTCConfiguration(),
                constraints: RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil),
                delegate: nil
            ))
            withExtendedLifetime(connection) {
                #expect(device.isInitialized)
            }
        }

        #expect(!device.isInitialized)
    }
}

/// An audio device without hardware, which only tells whether the engine holds it.
private final class SilentAudioDevice: NSObject, RTCAudioDevice, Sendable {
    private let delegate = OSAllocatedUnfairLock<(any RTCAudioDeviceDelegate)?>(uncheckedState: nil)

    let deviceInputSampleRate: Double = 48000
    let inputIOBufferDuration: TimeInterval = 0.01
    let inputNumberOfChannels = 1
    let inputLatency: TimeInterval = 0
    let deviceOutputSampleRate: Double = 48000
    let outputIOBufferDuration: TimeInterval = 0.01
    let outputNumberOfChannels = 1
    let outputLatency: TimeInterval = 0

    let isPlayoutInitialized = true
    let isPlaying = false
    let isRecordingInitialized = true
    let isRecording = false

    var isInitialized: Bool {
        delegate.withLockUnchecked { $0 != nil }
    }

    func initialize(with delegate: any RTCAudioDeviceDelegate) -> Bool {
        self.delegate.withLockUnchecked { $0 = delegate }
        return true
    }

    func terminateDevice() -> Bool {
        delegate.withLockUnchecked { $0 = nil }
        return true
    }

    func initializePlayout() -> Bool { true }
    func startPlayout() -> Bool { true }
    func stopPlayout() -> Bool { true }
    func initializeRecording() -> Bool { true }
    func startRecording() -> Bool { true }
    func stopRecording() -> Bool { true }
}
