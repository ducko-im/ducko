import AVFoundation
import DuckoCore
@preconcurrency import WebRTC

/// Google's WebRTC with Ducko's own audio code.
public struct WebRTCCallEngine: CallMediaEngine {
    typealias MakeAudioDevice = @Sendable (_ onEvent: @escaping @Sendable (CallMediaEvent) -> Void) -> VoiceAudioDevice
    typealias MakeCamera = @Sendable (_ id: String?) -> VideoCamera
    typealias MakeScreen = @Sendable () -> SharedScreen

    /// WebRTC's own log names addresses and whole descriptions, and its default depends on how the framework was built.
    private static let setUpLibrary: Void = {
        RTCSetMinDebugLogLevel(.none)
        RTCInitializeSSL()
    }()

    private let usesHardware: Bool
    private let makeAudioDevice: MakeAudioDevice
    private let makeCamera: MakeCamera
    private let makeScreen: MakeScreen
    private let configureFactory: @Sendable (RTCPeerConnectionFactory) -> Void

    /// Uses the user's microphone, speaker, camera and screen, or a tone and drawn pictures when a debug build runs with
    /// `DUCKO_CALL_SYNTHETIC_MEDIA=1`. With `except-screen` in place of the 1, the screen stays the user's.
    public init() {
        if BuildEnvironment.usesSyntheticCallMedia {
            self.init(usesHardware: false, makeScreen: BuildEnvironment.usesSyntheticCallScreen ? Self.makeSyntheticScreen : Self.makeSystemScreen) { onEvent in
                VoiceAudioDevice(directory: NoAudioDevices(), makeUnit: { SyntheticVoiceUnit(audio: ToneAudio()) }, onEvent: onEvent)
            }
        } else {
            self.init(usesHardware: true, makeCamera: Self.makeSystemCamera, makeScreen: Self.makeSystemScreen) { onEvent in
                VoiceAudioDevice(directory: SystemAudioDevices(), makeUnit: { VoiceProcessingUnit() }, onEvent: onEvent)
            }
        }
    }

    init(
        usesHardware: Bool, configureFactory: @escaping @Sendable (RTCPeerConnectionFactory) -> Void = { _ in },
        makeCamera: @escaping MakeCamera = makeSyntheticCamera, makeScreen: @escaping MakeScreen = makeSyntheticScreen,
        makeAudioDevice: @escaping MakeAudioDevice
    ) {
        self.usesHardware = usesHardware
        self.configureFactory = configureFactory
        self.makeAudioDevice = makeAudioDevice
        self.makeCamera = makeCamera
        self.makeScreen = makeScreen
    }

    @Sendable
    private static func makeSystemCamera(_ id: String?) -> VideoCamera {
        VideoCamera(id, directory: SystemCameras()) { CaptureUnit() }
    }

    @Sendable
    static func makeSyntheticCamera(_ id: String?) -> VideoCamera {
        VideoCamera(id, directory: SyntheticCameras()) { SyntheticCameraUnit() }
    }

    @Sendable
    private static func makeSystemScreen() -> SharedScreen {
        SharedScreen(SystemScreenUnit())
    }

    @Sendable
    private static func makeSyntheticScreen() -> SharedScreen {
        SharedScreen(SyntheticScreenUnit())
    }

    public func requestMicrophoneAccess() async -> Bool {
        guard usesHardware else { return true }
        return await AVCaptureDevice.requestAccess(for: .audio)
    }

    public func requestCameraAccess() async -> Bool {
        guard usesHardware else { return true }
        return await AVCaptureDevice.requestAccess(for: .video)
    }

    public func openCamera(_ id: String?) -> any CallCamera {
        makeCamera(id)
    }

    public func openScreen() -> any CallScreen {
        makeScreen()
    }

    public func makeSession() -> any CallMediaSession {
        Self.setUpLibrary
        return WebRTCCallSession(makeAudioDevice: makeAudioDevice, configureFactory: configureFactory)
    }
}
