import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

/// Lets a host take calls whose media does nothing. No test gets as far as a description.
struct SilentCallEngine: CallMediaEngine {
    var allowsMicrophone = true
    var allowsCamera = true
    /// Runs while macOS asks the user for the camera.
    var whileAskingForCamera: @Sendable () async -> Void = {}

    func requestMicrophoneAccess() async -> Bool {
        allowsMicrophone
    }

    func requestCameraAccess() async -> Bool {
        await whileAskingForCamera()
        return allowsCamera
    }

    func openCamera(_ id: String?) -> any CallCamera {
        ScriptedCamera(id: id)
    }

    func openScreen() -> any CallScreen {
        ScriptedScreen()
    }

    func makeSession() -> any CallMediaSession {
        SilentCallMedia()
    }
}

private struct SilentCallMedia: CallMediaSession {
    let events = AsyncStream<CallMediaEvent> { $0.finish() }

    func useNetwork(_: CallNetworkAccess) async throws {}
    func makeOffer(restartingICE _: Bool) async throws -> String { "" }
    func apply(offer _: String) async throws {}
    func makeAnswer() async throws -> String { "" }
    func apply(answer _: String) async throws {}
    func rollBack() async throws {}
    func addVideo(for _: CallVideoKind, inPlaceOf _: String?) async throws {}
    func addCandidate(_: CallICECandidate) async throws {}
    func setMuted(_: Bool) {}
    func chooseMicrophone(_: String?) {}
    func chooseSpeaker(_: String?) {}
    func show(_: any CallPicture, as _: CallVideoKind, in _: String) {}
    func hide(_: CallVideoKind) {}
    func peerPicture(in _: String) -> (any CallPicture)? { nil }
    func awaitPicture(in _: String) {}
    func close() {}
}

/// A connected account with nobody in its contact list.
@MainActor
final class StrangerCallAccounts: CallAccounts {
    var isConnected = true
    /// Nil when the server cannot be asked.
    var services: [ExternalServicesModule.Service]? = []

    func isConnected(_: UUID) -> Bool { isConnected }
    func address(of _: UUID) -> BareJID? { nil }
    func isDoNotDisturb(_: UUID) -> Bool { false }
    func isRoom(_: BareJID, accountID _: UUID) -> Bool { false }
    func canBeCalled(_: BareJID, accountID _: UUID) -> Bool { true }
    func askForCallSupport(of _: BareJID, accountID _: UUID) async {}
    func isMuted(_: BareJID, accountID _: UUID) async -> Bool { false }
    func takesVideo(_: FullJID, accountID _: UUID) -> Bool? { nil }
    func takesTwoVideos(_: FullJID, accountID _: UUID) -> Bool { false }
    func isContact(_: BareJID, accountID _: UUID, within _: Duration) async -> Bool { false }
    func archiveID(of _: XMPPMessage, accountID _: UUID) -> String? { nil }

    func services(accountID _: UUID) async throws -> [ExternalServicesModule.Service] {
        guard let services else { throw XMPPClientError.timeout }
        return services
    }

    func send(_: any XMPPStanza, accountID _: UUID) async throws {}
}

/// A call as the service would hold it, with a device of the caller to answer.
func makeCall(
    _ phase: Call.Phase, with peer: String = ChatWindowFixture.jidString, accountID: UUID = UUID(), _ change: (inout Call) -> Void = { _ in }
) throws -> Call {
    let jid = try #require(BareJID.parse(peer))
    var call = Call(
        id: UUID(), accountID: accountID, peer: jid, callID: "call", direction: .incoming, phase: phase, media: [.audio],
        startedAt: Date(timeIntervalSince1970: 1_800_000_000), proposedAt: .now
    )
    call.peerDevice = FullJID(bareJID: jid, resourcePart: "phone")
    change(&call)
    return call
}
