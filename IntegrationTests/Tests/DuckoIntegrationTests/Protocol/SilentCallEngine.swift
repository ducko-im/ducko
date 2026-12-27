import CoreGraphics
import DuckoCore
import Foundation
import os

/// Stands in for the media of calls whose signalling is under test. A side counts as connected once both descriptions are
/// in place, and says so by itself.
final class SilentCallEngine: CallMediaEngine {
    private let latest = OSAllocatedUnfairLock<SilentCallMedia?>(initialState: nil)

    /// The media of the call that began last.
    var media: SilentCallMedia? {
        latest.withLock { $0 }
    }

    func requestMicrophoneAccess() async -> Bool {
        true
    }

    func requestCameraAccess() async -> Bool {
        true
    }

    func openCamera(_: String?) -> any CallCamera {
        SilentCallCamera()
    }

    func openScreen() -> any CallScreen {
        SilentCallScreen()
    }

    func makeSession() -> any CallMediaSession {
        let media = SilentCallMedia()
        latest.withLock { $0 = media }
        return media
    }
}

final class SilentCallMedia: CallMediaSession {
    let events: AsyncStream<CallMediaEvent>
    private let continuation: AsyncStream<CallMediaEvent>.Continuation
    private let ufrag = String(UUID().uuidString.prefix(8))
    private let peerCandidates = OSAllocatedUnfairLock(initialState: [String]())

    init() {
        (self.events, self.continuation) = AsyncStream.makeStream()
    }

    /// Finds an own address, as the engine does when the network changes.
    func find(address: String) {
        let line = "candidate:1 1 udp 2122260223 \(address) 50001 typ host generation 0 ufrag \(ufrag)"
        continuation.yield(.candidateFound(CallICECandidate(contentName: "0", line: line)))
    }

    /// Whether the peer announced `address`.
    func knows(address: String) -> Bool {
        peerCandidates.withLock { $0.contains { $0.contains(" \(address) ") } }
    }

    func useNetwork(_: CallNetworkAccess) async throws {}

    func makeOffer(restartingICE _: Bool) async throws -> String {
        description(setup: "actpass")
    }

    func apply(offer _: String) async throws {}

    func makeAnswer() async throws -> String {
        continuation.yield(.connectionChanged(.connected))
        return description(setup: "active")
    }

    func apply(answer _: String) async throws {
        continuation.yield(.connectionChanged(.connected))
    }

    func rollBack() async throws {}
    func addVideo(for _: CallVideoKind, inPlaceOf _: String?) async throws {}

    func addCandidate(_ candidate: CallICECandidate) async throws {
        peerCandidates.withLock { $0.append(candidate.line) }
    }

    func setMuted(_: Bool) {}
    func chooseMicrophone(_: String?) {}
    func chooseSpeaker(_: String?) {}
    func show(_: any CallPicture, as _: CallVideoKind, in _: String) {}
    func hide(_: CallVideoKind) {}
    func peerPicture(in _: String) -> (any CallPicture)? { nil }
    func awaitPicture(in _: String) {}

    func close() {
        continuation.finish()
    }

    private func description(setup: String) -> String {
        [
            "v=0", "o=- 0 0 IN IP4 0.0.0.0", "s=-", "t=0 0", "a=group:BUNDLE 0",
            "m=audio 9 UDP/TLS/RTP/SAVPF 96", "a=mid:0", "a=sendrecv", "a=ice-ufrag:\(ufrag)", "a=ice-pwd:0123456789abcdefghijkl",
            "a=fingerprint:sha-256 \(Array(repeating: "AB", count: 32).joined(separator: ":"))", "a=setup:\(setup)",
            "a=rtcp-mux", "a=rtpmap:96 opus/48000/2"
        ].map { $0 + "\r\n" }.joined()
    }
}

/// A camera that shows nothing.
final class SilentCallCamera: CallCamera, CallPicture {
    let events = AsyncStream<CallCameraEvent> { $0.finish() }
    let size: CGSize? = nil

    func sizes() -> AsyncStream<CGSize> {
        AsyncStream { $0.finish() }
    }

    var picture: any CallPicture {
        self
    }

    func choose(_: String?) {}
    func close() {}
}

/// A screen nobody ever chooses.
final class SilentCallScreen: CallScreen, CallScreenPlace {
    let events = AsyncStream<CallScreenEvent> { $0.finish() }
    let picture: any CallPicture = SilentCallCamera()
    let frame: CGRect? = nil
    let windowID: CGWindowID? = nil

    var place: any CallScreenPlace {
        self
    }

    func frames() -> AsyncStream<CGRect?> {
        AsyncStream { $0.finish() }
    }

    func close() {}
}
