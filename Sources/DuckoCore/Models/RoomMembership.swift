import DuckoXMPP

/// Whether the user is in a room on a connected account, and why not when they are not.
public enum RoomMembership: Sendable, Equatable {
    case joining
    case joined
    case notJoined
    case removed(RoomRemoval)
    /// An owner destroyed the room. This is stored with the conversation, not kept as live state.
    case destroyed(RoomDestruction)
    case refused(RoomJoinRefusal)

    /// How the user can get back into the room from here.
    public var rejoinOption: RoomRejoinOption {
        switch self {
        case .joining, .joined:
            .none
        case .notJoined:
            .rejoin
        case let .removed(removal):
            switch removal.kind {
            case .kicked: .rejoin
            case .banned, .membershipRevoked: .none
            }
        case .destroyed:
            .none
        case let .refused(refusal):
            switch refusal.reason {
            case .banned, .membersOnly: .none
            case .passwordRequired, .nicknameInUse, .nicknameInvalid, .nicknameReserved: .joinDialog
            case .roomCreationRestricted, .other: .rejoin
            }
        }
    }

    /// The state as a short label.
    public var displayText: String {
        switch self {
        case .joining: "Joining…"
        case .joined: "Joined"
        case .notJoined: "Not joined"
        case let .removed(removal): removal.displayText
        case let .destroyed(destruction): destruction.displayText
        case let .refused(refusal): refusal.displayText
        }
    }
}

/// How the user was put out of a room, by whom and why, as far as the room said.
public struct RoomRemoval: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case kicked
        case banned
        /// The user is no longer a member of a members-only room.
        case membershipRevoked
    }

    public let kind: Kind
    public let actor: String?
    public let reason: String?

    public init(kind: Kind, actor: String?, reason: String?) {
        self.kind = kind
        self.actor = actor
        self.reason = reason
    }

    public var displayText: String {
        let summary = switch kind {
        case .kicked: "Removed"
        case .banned: "Banned"
        case .membershipRevoked: "Removed from the members"
        }
        return summary + (actor?.collapsedToOneLine.map { " by \($0)" } ?? "") + (reason?.collapsedToOneLine.map { ": \($0)" } ?? "")
    }
}

/// Why an owner destroyed a room and which room replaces it, as far as they said.
public struct RoomDestruction: Sendable, Equatable {
    public let reason: String?
    public let replacement: BareJID?

    public init(reason: String?, replacement: BareJID?) {
        self.reason = reason
        self.replacement = replacement
    }

    public var displayText: String {
        "Destroyed" + (reason?.collapsedToOneLine.map { ": \($0)" } ?? "")
    }
}

/// Why a room refused a join, and the nickname the join asked for.
public struct RoomJoinRefusal: Sendable, Equatable {
    public enum Reason: Sendable, Equatable {
        case banned
        case membersOnly
        case passwordRequired
        case nicknameInUse
        case nicknameInvalid
        /// The room locks nicknames down, and the user has a reserved one to use.
        case nicknameReserved
        /// The room does not exist, and the service lets only some users create rooms.
        case roomCreationRestricted
        /// Any other condition, as its readable phrase.
        case other(String)
    }

    /// The stanza error condition the room refused with.
    public let condition: XMPPStanzaError.Condition
    /// The room's own words, as it sent them.
    public let text: String?
    public let attemptedNickname: String?

    public init(condition: XMPPStanzaError.Condition, text: String?, attemptedNickname: String?) {
        self.condition = condition
        self.text = text
        self.attemptedNickname = attemptedNickname
    }

    public init(_ error: XMPPStanzaError, attemptedNickname: String?) {
        self.init(condition: error.condition, text: error.text, attemptedNickname: attemptedNickname)
    }

    public var reason: Reason {
        switch condition {
        case .forbidden: .banned
        case .registrationRequired: .membersOnly
        case .notAuthorized: .passwordRequired
        case .conflict: .nicknameInUse
        case .jidMalformed: .nicknameInvalid
        case .notAcceptable: .nicknameReserved
        case .notAllowed: .roomCreationRestricted
        case .badRequest, .featureNotImplemented, .gone, .internalServerError, .itemNotFound,
             .policyViolation, .recipientUnavailable, .redirect, .remoteServerNotFound, .remoteServerTimeout,
             .resourceConstraint, .serviceUnavailable, .subscriptionRequired, .undefinedCondition, .unexpectedRequest:
            .other(condition.displayText)
        }
    }

    /// Whether the room will refuse every later join the same way, so it is no longer joined on connect.
    public var isDefinitive: Bool {
        switch reason {
        case .banned, .membersOnly: true
        case .passwordRequired, .nicknameInUse, .nicknameInvalid, .nicknameReserved, .roomCreationRestricted, .other: false
        }
    }

    /// The room's own words on one line when it gave any, else a phrase for the reason.
    public var displayText: String {
        "Refused: " + (text?.collapsedToOneLine ?? reasonPhrase)
    }

    private var reasonPhrase: String {
        switch reason {
        case .banned: "banned"
        case .membersOnly: "members only"
        case .passwordRequired: "the room needs a password"
        case .nicknameInUse: "the nickname is taken"
        case .nicknameInvalid: "the nickname is not allowed"
        case .nicknameReserved: "use your reserved nickname"
        case .roomCreationRestricted: "the room does not exist, and you cannot create it"
        case let .other(phrase): phrase
        }
    }
}

/// What a room the user is not in offers to get back in.
public enum RoomRejoinOption: Sendable, Equatable {
    /// Join again under the stored nickname.
    case rejoin
    /// Join through the Join Room form, where the nickname or password can be changed.
    case joinDialog
    /// No way back to offer: the user is in the room or joining it, the room was destroyed, or only a room admin can let
    /// them back in.
    case none
}
