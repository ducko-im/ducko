import CWebRTCAudio
import WebRTC

extension RTCPeerConnectionFactory {
    /// Creates a factory that plays and records through `audioDevice` instead of WebRTC's own audio code.
    convenience init(audioDevice: any RTCAudioDevice) {
        self.init(
            encoderFactory: VideoEncoderFactory(),
            decoderFactory: VideoDecoderFactory(),
            audioDevice: audioDevice
        )
    }
}
