import DuckoXMPP
import Foundation

/// What one connection of an account has heard about the account's own avatar, and which read of the own vCard follows
/// from it. One read runs at a time. The claims that arrive meanwhile are decided on together once it ends.
struct OwnAvatarSession {
    /// What another of the account's resources, or the account's own avatar metadata, says the picture is.
    enum Claim: Hashable {
        /// The hash in another resource's presence, or nil for its empty photo.
        case hash(String?)
        /// The id in the account's avatar metadata, in lower case, or nil when it names none.
        case metadata(String?)
    }

    enum Read {
        case plain
        /// Presence without the hash goes out before the vCard is read (XEP-0153 §4.4).
        case resetting
    }

    /// Tells the connection apart from earlier ones.
    let id = UUID()
    private var isReading = false
    private var hasEndedFirstRead = false
    /// The mark the last read began with when it failed, or nil when it succeeded or a publication took effect since.
    private var failedReadMark: PresenceModule.OwnAvatarMark?
    /// Whether a publication took effect since the running read began, so its answer may be older.
    private var isReadVoid = false
    private var runningPublications = 0
    private var claims: Set<Claim> = []
    /// The hashes the advertised one was reset for. A server that stamps a stale hash onto the reset itself would
    /// otherwise have two sessions reset each other without end.
    private var resetHashes: Set<String?> = []

    // MARK: - Claims

    mutating func collect(_ claim: Claim) {
        claims.insert(claim)
    }

    /// Decides on the collected claims, which uses them up, and starts the read they need, or returns nil when they
    /// need none. While a read or a publication runs, or before the first read has ended, it returns nil and keeps
    /// them.
    ///
    /// Without claims, a read is needed when the own avatar is unknown, as after a withholding that ended while
    /// something ran. It is not when the last read failed and no withholding has ended since that read began. `mark` is
    /// the present one.
    mutating func startReadForClaims(isAvatarKnown: Bool, knownHash: String?, mark: PresenceModule.OwnAvatarMark) -> Read? {
        guard isIdle else { return nil }
        guard !claims.isEmpty else {
            // Only a claim, a presence or the end of a withholding retries a failed read, or a server that keeps failing
            // would be asked without end.
            guard !isAvatarKnown, failedReadMark != mark else { return nil }
            beginRead()
            return .plain
        }
        var needsRead = isReadOwed(isAvatarKnown: isAvatarKnown)
        var needsReset = false
        for claim in claims {
            switch claim {
            case let .hash(hash):
                // An empty photo asks to read the vCard even while no picture is known (XEP-0153 §4.3).
                if hash == nil || hash != knownHash { needsRead = true }
                if isAvatarKnown, hash != knownHash, resetHashes.insert(hash).inserted { needsReset = true }
            case let .metadata(id):
                if id != knownHash { needsRead = true }
            }
        }
        claims.removeAll()
        guard needsRead else { return nil }
        beginRead()
        return needsReset ? .resetting : .plain
    }

    /// Starts the read that another resource's presence leads to when the own avatar is unknown, as once the last
    /// resource without avatar support left, or when the last read failed. Returns whether it did.
    mutating func startReadForPresence(isAvatarKnown: Bool) -> Bool {
        guard isIdle, isReadOwed(isAvatarKnown: isAvatarKnown) else { return false }
        beginRead()
        return true
    }

    private func isReadOwed(isAvatarKnown: Bool) -> Bool {
        !isAvatarKnown || failedReadMark != nil
    }

    private var isIdle: Bool {
        hasEndedFirstRead && !isReading && runningPublications == 0
    }

    // MARK: - Reads

    /// Starts the read every connection begins with. Returns false when it has started already.
    mutating func startFirstRead() -> Bool {
        guard !hasEndedFirstRead, !isReading else { return false }
        beginRead()
        return true
    }

    private mutating func beginRead() {
        isReading = true
        isReadVoid = false
    }

    /// Takes in that the vCard was read and holds the picture with `hash`, or none. Returns false when a publication took
    /// effect meanwhile, whose result stands.
    mutating func receiveAnswer(hash: String?) -> Bool {
        guard !isReadVoid else { return false }
        failedReadMark = nil
        if hash == nil {
            // This read already retrieved the vCard an empty photo asks to retrieve.
            claims.remove(.hash(nil))
        }
        return true
    }

    /// Takes in that the read that began with `mark` failed, unless a publication took effect meanwhile.
    mutating func receiveFailure(since mark: PresenceModule.OwnAvatarMark) {
        guard !isReadVoid else { return }
        failedReadMark = mark
    }

    mutating func endRead() {
        isReading = false
        hasEndedFirstRead = true
    }

    // MARK: - Publications

    mutating func beginPublication() {
        runningPublications += 1
    }

    /// Notes that this device's own picture, or its removal, is in the vCard.
    mutating func publicationTookEffect() {
        failedReadMark = nil
        isReadVoid = isReading
    }

    mutating func endPublication() {
        runningPublications -= 1
    }
}
