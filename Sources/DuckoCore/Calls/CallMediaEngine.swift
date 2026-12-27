/// Records, sends and plays the media of calls. Without one a host neither takes nor places calls.
public protocol CallMediaEngine: Sendable {
    /// Whether Ducko may use the microphone. Asks the user the first time, and only then takes long to answer.
    func requestMicrophoneAccess() async -> Bool

    /// Whether Ducko may use the cameras, asked like `requestMicrophoneAccess()`.
    func requestCameraAccess() async -> Bool

    /// Turns on the camera with the id of a `CallCameraDevice`, or the system's choice with `nil` or when that one is not
    /// there, and returns at once. Asks for no permission: without `requestCameraAccess()` the camera fails. Nobody but the
    /// user sees its picture until a session shows it.
    func openCamera(_ id: String?) -> any CallCamera

    /// Has the system ask the user which display or window to share, and returns at once. Nothing is captured before they
    /// chose, and nobody sees it until a session shows it.
    func openScreen() -> any CallScreen

    /// Creates the media of a call that is being placed or rings, and returns at once. The audio hardware can take many
    /// seconds, so it is made ready in the background from here on. Until the first description neither the microphone nor
    /// the network is used.
    func makeSession() -> any CallMediaSession
}

/// What a video of a call is for.
public enum CallVideoKind: Sendable, CaseIterable {
    case camera
    case screen
}

/// The media of one call. Descriptions and candidates are SDP text, as the engine reads and writes it.
///
/// Whoever negotiates calls the methods that take or make a description one at a time. The methods that are not `async`
/// return at once, whatever state the audio hardware is in, and work from the start.
public protocol CallMediaSession: Sendable {
    /// What happens in the session, for a single reader. Ends once the session is closed.
    var events: AsyncStream<CallMediaEvent> { get }

    /// Decides how the peer may be reached. Without it no description can be made or applied. A later call replaces the
    /// servers, whose credentials expire, for the next restart of ICE.
    func useNetwork(_ access: CallNetworkAccess) async throws

    // MARK: - Descriptions

    /// Makes an offer and applies it as the own description. It carries no candidates, which follow as events. With
    /// `restartingICE` it has new credentials.
    func makeOffer(restartingICE: Bool) async throws -> String

    /// Applies the peer's offer. When it throws, the session is as it was before.
    func apply(offer: String) async throws

    /// Makes the answer to the peer's offer and applies it, like an own offer. It takes every video both ways. When it throws,
    /// the peer's offer is still open, for example because nothing in one of its contents can be used.
    func makeAnswer() async throws -> String

    /// Applies the peer's answer to the own offer. When it throws, the offer is still open.
    func apply(answer: String) async throws

    /// Withdraws the offer of either side that has no answer yet, if there is one, and the video that `addVideo` prepared
    /// since the last answer. Media that flows goes on.
    func rollBack() async throws

    /// Prepares a video in both directions, which the next own offer adds, in the place of the one called `unusedName` if there
    /// is any. `kind` decides which codecs the offer prefers. Nothing is sent in it before something is shown there.
    func addVideo(for kind: CallVideoKind, inPlaceOf unusedName: String?) async throws

    /// Adds a candidate of the peer, which belongs to the description it applied last.
    func addCandidate(_ candidate: CallICECandidate) async throws

    // MARK: - Audio

    /// While muted the peer gets silence, but the microphone stays open to notice speech.
    func setMuted(_ isMuted: Bool)

    /// Takes the microphone with the id of a `CallAudioDevice`, or the system's choice with `nil` or once that one is gone.
    func chooseMicrophone(_ id: String?)

    /// Takes the speaker like `chooseMicrophone(_:)` does the microphone.
    func chooseSpeaker(_ id: String?)

    // MARK: - Video

    /// Sends `picture` in the video `contentName`, once both sides agreed on that. No description changes. A screen goes out
    /// sharp rather than smooth, and in the place of a camera shown there.
    func show(_ picture: any CallPicture, as kind: CallVideoKind, in contentName: String)

    /// Stops sending the picture of the camera or the screen at once. The peer gets black instead for a moment, so that no app
    /// keeps the last picture, and then nothing. When something else is shown in the same video, the peer goes on with that.
    func hide(_ kind: CallVideoKind)

    /// What the peer sends in the video `contentName`. Nil until `awaitPicture(in:)` took effect, as it has once
    /// `pictureArrived(contentName:)` comes.
    func peerPicture(in contentName: String) -> (any CallPicture)?

    /// Reports the next frame the peer sends in the video `contentName` as `pictureArrived(contentName:)`.
    func awaitPicture(in contentName: String)

    /// Ends the media for good. The microphone and the network fall silent without waiting for the audio hardware, and
    /// calls still running throw. Closing twice does nothing.
    func close()
}

public enum CallMediaEvent: Sendable, Equatable {
    /// The engine found an address of its own.
    case candidateFound(CallICECandidate)
    case connectionChanged(CallConnectionState)
    /// `false` when the audio hardware did not start or stopped responding within the engine's own limit. The session goes
    /// on, and audio may come back, for example after another device is chosen.
    case audioRunning(Bool)
    /// The devices to choose from or those in use changed. Also sent when they are first known.
    case audioDevicesChanged(CallAudioDevices)
    /// The user started or stopped speaking into the muted microphone.
    case speakingWhileMuted(Bool)
    /// The peer sent the frame that `awaitPicture(in:)` asked for.
    case pictureArrived(contentName: String)
}

/// The state of the encrypted connection to the peer.
public enum CallConnectionState: Sendable {
    case connecting
    case connected
    /// Nothing arrives, which can pass by itself.
    case disconnected
    /// Only a restart of ICE can bring it back.
    case failed
}

/// An address the media may flow through.
public struct CallICECandidate: Sendable, Hashable {
    /// The content it belongs to, which SDP calls `mid`.
    public let contentName: String
    /// The value of the SDP attribute, which starts with `candidate:`.
    public let line: String

    public init(contentName: String, line: String) {
        self.contentName = contentName
        self.line = line
    }
}

public struct CallAudioDevice: Sendable, Hashable, Identifiable {
    /// Stays the same when the device is connected again.
    public let id: String
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

public struct CallAudioDevices: Sendable, Hashable {
    public let microphones: [CallAudioDevice]
    public let speakers: [CallAudioDevice]
    /// The microphone in use, or `nil` when there is none.
    public let microphone: CallAudioDevice?
    /// The speaker in use, or `nil` when there is none.
    public let speaker: CallAudioDevice?

    public init(microphones: [CallAudioDevice], speakers: [CallAudioDevice], microphone: CallAudioDevice?, speaker: CallAudioDevice?) {
        self.microphones = microphones
        self.speakers = speakers
        self.microphone = microphone
        self.speaker = speaker
    }
}
