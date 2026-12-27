import DuckoCore
import Foundation
import WebRTC

/// Turns what the engine reports about a connection into events of the call.
final class PeerConnectionObserver: NSObject, RTCPeerConnectionDelegate, Sendable {
    private let onEvent: @Sendable (CallMediaEvent) -> Void

    init(onEvent: @escaping @Sendable (CallMediaEvent) -> Void) {
        self.onEvent = onEvent
    }

    func peerConnection(_: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {
        guard let contentName = candidate.sdpMid else { return }
        onEvent(.candidateFound(CallICECandidate(contentName: contentName, line: candidate.sdp)))
    }

    func peerConnection(_: RTCPeerConnection, didChange newState: RTCPeerConnectionState) {
        let state: CallConnectionState? = switch newState {
        case .connecting: .connecting
        case .connected: .connected
        case .disconnected: .disconnected
        case .failed: .failed
        case .new, .closed: nil
        @unknown default: nil
        }
        if let state { onEvent(.connectionChanged(state)) }
    }

    func peerConnection(_: RTCPeerConnection, didChange _: RTCSignalingState) {}
    func peerConnection(_: RTCPeerConnection, didAdd _: RTCMediaStream) {}
    func peerConnection(_: RTCPeerConnection, didRemove _: RTCMediaStream) {}
    func peerConnectionShouldNegotiate(_: RTCPeerConnection) {}
    func peerConnection(_: RTCPeerConnection, didChange _: RTCIceConnectionState) {}
    func peerConnection(_: RTCPeerConnection, didChange _: RTCIceGatheringState) {}
    func peerConnection(_: RTCPeerConnection, didRemove _: [RTCIceCandidate]) {}
    func peerConnection(_: RTCPeerConnection, didOpen _: RTCDataChannel) {}
}
