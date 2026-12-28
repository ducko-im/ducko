import DuckoXMPP
import Foundation

/// A call this device knows of, on it or on another of the user's devices. Its view-facing parts use strings instead of
/// DuckoXMPP types, so DuckoUI can show it without importing DuckoXMPP.
public struct Call: Sendable, Identifiable {
    public enum Direction: Sendable {
        case incoming
        case outgoing
    }

    public enum Phase: Sendable {
        /// Placed here, and no device of the peer has said yet that it rings.
        case proposing
        /// Placed here, and a device of the peer rings.
        case peerRinging
        /// Incoming, and ringing here.
        case ringingHere
        /// Incoming, and not ringing here. Nobody is told.
        case quiet
        /// Placed on another of the user's devices.
        case placedElsewhere
        /// Nobody answered in time as far as this device knows, and an answer given elsewhere may still turn up.
        case undecided
        /// Answered, with this device in it, and the media does not flow yet.
        case connecting
        case live
    }

    public let id: UUID
    public let accountID: UUID
    let peer: BareJID
    /// The id both sides know the call by.
    public internal(set) var callID: String
    /// The ids of the proposals that lost against this one when both sides called at once, up to `lostLimit` of the other
    /// side's.
    public internal(set) var lostCallIDs: [String] = []
    /// How many losing proposals of the other side a call remembers, since they can go on forever.
    static let lostLimit = 8
    public internal(set) var direction: Direction
    public internal(set) var phase: Phase
    public internal(set) var media: [JingleMedia]
    /// When the call was proposed.
    public internal(set) var startedAt: Date
    /// `startedAt` on the clock the limits are measured with.
    var proposedAt: ContinuousClock.Instant
    /// The caller's device, and for a call placed here the one that answered.
    var peerDevice: FullJID?
    /// The id of the message that proposed a call placed here, which a bounce names.
    var proposalStanzaID: String?
    /// When the media first flowed.
    public internal(set) var connectedAt: Date?
    var connectedInstant: ContinuousClock.Instant?

    /// The id the account's archive gave the proposal, which tells other devices how far a chat was read.
    var serverID: String?
    /// How this device learned of the call, which decides whether it can count as unread.
    var source = ArrivalHandling.Source.live
    /// The message another process, or an earlier run, stored for the call.
    var adoptedMessageID: UUID?

    /// Whether the user accepted the call and it is still being prepared.
    public internal(set) var isAnswering = false
    /// Whether another of the user's devices answered as well, and the caller has not chosen one.
    var isAnsweredElsewhereToo = false
    /// Whether another device of the peer than `peerDevice` answered or declined the call placed here as well. A goodbye then
    /// counts only from `peerDevice`.
    var hasOtherPeerDevice = false
    /// Whether an answer or ending may have been missed. A new session raises that question, and a catch-up that read the
    /// archive to its end, or found that the server keeps none, settles it.
    var hasGap = false
    /// Whether the call became known from an archive that was not read to its end. It rings only once a later read shows that
    /// nobody answered.
    var waitsForArchive = false
    /// Whether the call rang here at some point.
    public internal(set) var hasRung = false

    /// Whether the media stopped flowing and Ducko tries to bring it back.
    public internal(set) var isReconnecting = false
    /// Whether the call lost its signalling for good. It goes on as long as the media flows, and nothing can be added.
    public internal(set) var isDetached = false
    public internal(set) var isMuted = false
    /// Whether the user speaks into the muted microphone.
    public internal(set) var isSpeakingWhileMuted = false
    /// Whether the audio hardware does not respond.
    public internal(set) var hasAudioTrouble = false
    /// Nil until the devices are known.
    public internal(set) var audioDevices: CallAudioDevices?

    /// The user's camera, from the preview on, or `nil` while it is off.
    public internal(set) var camera: CallOwnCamera?
    /// Why the camera went off by itself, until the user has seen that or turns it on again.
    public internal(set) var cameraProblem: CallCameraProblem?
    /// The screen the user shares, from when they are asked which one, or `nil` while there is none.
    public internal(set) var screen: CallOwnScreen?
    /// Why sharing ended by itself, until the user has seen that or shares again.
    public internal(set) var screenProblem: CallScreenProblem?
    /// What the peer's camera shows, from its first frame until it stops, and `nil` while it shows nothing.
    public internal(set) var peerPicture: (any CallPicture)?
    /// The peer's screen, like `peerPicture`.
    public internal(set) var peerScreen: (any CallPicture)?
    /// Whether both sides agreed on a video, which the other app then takes.
    var hasVideo = false

    /// The message that stands for the call in its chat.
    public var messageID: UUID {
        adoptedMessageID ?? id
    }

    public var peerJIDString: String {
        peer.description
    }

    /// Whether the call rings or runs on this device, which one at a time can.
    public var isCurrent: Bool {
        switch phase {
        case .proposing, .peerRinging, .ringingHere, .connecting, .live: true
        case .quiet, .placedElsewhere, .undecided: false
        }
    }

    /// Whether this device placed the call, whether or not it was answered.
    var isPlacedHere: Bool {
        direction == .outgoing && isCurrent
    }

    /// Whether this device placed the call and it has no answer.
    var isWaitingForAnswer: Bool {
        switch phase {
        case .proposing, .peerRinging: true
        case .ringingHere, .quiet, .placedElsewhere, .undecided, .connecting, .live: false
        }
    }

    /// Whether this device is in the call.
    var isAnsweredHere: Bool {
        switch phase {
        case .connecting, .live: true
        case .proposing, .peerRinging, .ringingHere, .quiet, .placedElsewhere, .undecided: false
        }
    }

    /// Whether the call came in and can still be answered or declined here.
    public var isWaitingHere: Bool {
        switch phase {
        case .ringingHere, .quiet: true
        case .proposing, .peerRinging, .placedElsewhere, .undecided, .connecting, .live: false
        }
    }

    var isAnswerable: Bool {
        isWaitingHere && !isAnswering && peerDevice != nil
    }

    func has(callID: String) -> Bool {
        self.callID == callID || lostCallIDs.contains(callID)
    }

    func isWith(_ peer: BareJID, accountID: UUID) -> Bool {
        self.peer == peer && self.accountID == accountID
    }
}

/// How a call ended, as its record tells it.
public enum CallOutcome: String, Sendable, Codable {
    case answered
    case answeredElsewhere = "answered-elsewhere"
    case declined
    case declinedElsewhere = "declined-elsewhere"
    case missed
    /// Missed because another call rang or ran here.
    case missedWhileOnCall = "missed-while-on-call"
    case busy
    case noAnswer = "no-answer"
    case cancelled
    case failed
}

/// Why a call failed or was cut off.
public enum CallProblem: Sendable, Hashable, Codable {
    case connectionLost
    case microphoneNotAllowed
    case notEncrypted
    case noCommonFormat
    /// What the server or the other app said, as a readable phrase.
    case refused(text: String)

    init?(_ reason: CallEndReason?) {
        switch reason?.condition {
        case .securityError:
            self = .notEncrypted
        case .connectivityError, .failedTransport, .timeout, .gone:
            self = .connectionLost
        case .failedApplication, .incompatibleParameters, .mediaError, .unsupportedApplications, .unsupportedTransports:
            self = .noCommonFormat
        case .alternativeSession, .busy, .cancel, .decline, .expired, .generalError, .success, nil:
            return nil
        }
    }
}

public struct CallEnding: Sendable, Equatable {
    public let outcome: CallOutcome
    public let problem: CallProblem?
    /// How long the call lasted from when the media first flowed.
    public let length: Duration?
}

/// What happened to a call, for its record.
enum CallChange: Equatable {
    /// The call became known.
    case began
    /// Either side showed its camera for the first time in what began as an audio call.
    case becameVideo
    /// Someone answered it here, or answered it after it was placed here.
    case answered
    /// The other side called at the same moment. The call may have the id and direction of the other proposal now, and
    /// names the id that lost.
    case merged
    case ended(CallEnding)
}

public enum CallError: Error, LocalizedError, Equatable {
    case unavailable
    case invalidJID(String)
    case notConnected
    case reconnecting
    case anotherCall
    case notRinging
    case microphoneNotAllowed
    /// The screen would replace the camera, which is on, for which the user has to be asked.
    case screenReplacesCamera
    /// Going on would show the user's address to someone outside the contact list, for which the user has to be asked.
    case directConnectionNeedsConsent
    case relaysUnknown

    public var errorDescription: String? {
        switch self {
        case .unavailable: "Calls are not available here"
        case let .invalidJID(string): "Invalid JID: \(string)"
        case .notConnected: notConnectedDescription
        case .reconnecting: "Ducko is reconnecting. Try again in a moment."
        case .anotherCall: "You are already on a call"
        case .notRinging: "The call is no longer ringing"
        case .microphoneNotAllowed: "Ducko may not use the microphone. Allow it in System Settings > Privacy & Security > Microphone."
        case .screenReplacesCamera: "The other app shows one video at a time, so your screen replaces your camera"
        case .directConnectionNeedsConsent: "The call would show your IP address to someone who is not in your contacts"
        case .relaysUnknown: "The server did not say how to keep your IP address private. Try again."
        }
    }
}
