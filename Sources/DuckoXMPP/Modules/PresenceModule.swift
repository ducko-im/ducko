import Logging
import struct os.OSAllocatedUnfairLock

private let log = Logger(label: "im.ducko.xmpp.presence")

/// What a `PresenceModule` knows about the account's own avatar and its other resources, for the module that takes over
/// when the stream is resumed. The server keeps its presence state across a resume (XEP-0198 §5), so it does not send
/// the other resources' presence again. A presence the new module sends before the vCard is read again still carries
/// the hash.
public struct PresenceResumeState: Sendable {
    fileprivate let ownAvatar: PresenceModule.OwnAvatar
    fileprivate let resourcesWithoutAvatarUpdate: Set<String>
}

/// Tracks presence for contacts and sends initial available presence on connect.
public final class PresenceModule: XMPPModule, Sendable {
    private struct State {
        var context: ModuleContext?
        /// Presence map keyed by bare JID → resource → presence.
        var presences: [BareJID: [String: XMPPPresence]] = [:]
        /// Own avatar for vCard-based avatar presence broadcasts (XEP-0153).
        var ownAvatar = OwnAvatar.notReady
        /// The account's other resources whose presence carries no avatar update element. They could change the vCard
        /// unseen, so while any is online the own avatar hash is not advertised (XEP-0153 §4.3).
        var resourcesWithoutAvatarUpdate: Set<String> = []
        /// The own avatar a resume carried over, advertised once the session turns out resumed.
        var resumedAvatar: OwnAvatar?
    }

    fileprivate enum OwnAvatar {
        /// The own avatar is not known yet, so presence must not claim there is none.
        case notReady
        case known(hash: String?)
    }

    private let state: OSAllocatedUnfairLock<State>
    private let capsModule: CapsModule?

    /// A resumed session applies the own avatar `resuming` carried. A fresh one drops all of it
    /// (`handleSessionEstablished`).
    public init(capsModule: CapsModule? = nil, resuming: PresenceResumeState? = nil) {
        self.capsModule = capsModule
        var initial = State()
        if let resuming {
            initial.resumedAvatar = resuming.ownAvatar
            initial.resourcesWithoutAvatarUpdate = resuming.resourcesWithoutAvatarUpdate
        }
        self.state = OSAllocatedUnfairLock(initialState: initial)
    }

    public func setUp(_ context: ModuleContext) {
        state.withLock { $0.context = context }
    }

    // MARK: - Lifecycle

    public func handleSessionEstablished(resumed: Bool) {
        state.withLock { state in
            defer { state.resumedAvatar = nil }
            if resumed {
                state.ownAvatar = state.resumedAvatar ?? state.ownAvatar
            } else {
                // A fresh session gets every presence anew, so the carried resources go.
                state.resourcesWithoutAvatarUpdate.removeAll()
            }
        }
    }

    public func handleConnect() async throws {
        guard let context = state.withLock({ $0.context }) else { return }
        var presence = XMPPPresence()
        decorate(&presence)
        try await context.sendStanza(presence)
        log.info("Sent initial available presence")
    }

    /// Keeps what it knows about the account's own avatar and other resources, which a resume carries over
    /// (`resumeState`).
    public func handleDisconnect() async {
        state.withLock { $0.presences.removeAll() }
    }

    // MARK: - Dispatch

    public func handlePresence(_ presence: XMPPPresence) throws {
        guard let from = presence.from else { return }
        let context = state.withLock { $0.context }

        if let handled = handleSubscriptionPresence(from: from, type: presence.presenceType, context: context) {
            return
        }

        let bareJID = from.bareJID
        let resource: String = switch from {
        case let .full(fullJID): fullJID.resourcePart
        case .bare: ""
        }

        let vcardUpdate = presence.element.child(named: "x", namespace: XMPPNamespaces.vcardAvatarUpdate)
        let otherOwnResource = otherOwnResource(from, connectedJID: context?.connectedJID())

        state.withLock { state in
            if let otherOwnResource {
                if presence.presenceType == nil, vcardUpdate == nil {
                    state.resourcesWithoutAvatarUpdate.insert(otherOwnResource)
                } else if state.resourcesWithoutAvatarUpdate.remove(otherOwnResource) != nil, state.resourcesWithoutAvatarUpdate.isEmpty {
                    // The last of them may have changed the vCard, so the hash is advertised again only once the vCard
                    // is re-read (XEP-0153 §4.3).
                    state.ownAvatar = .notReady
                }
            }
            if presence.presenceType == .unavailable {
                state.presences[bareJID]?.removeValue(forKey: resource)
                if state.presences[bareJID]?.isEmpty == true {
                    state.presences.removeValue(forKey: bareJID)
                }
            } else if presence.presenceType == nil {
                // nil type means available
                state.presences[bareJID, default: [:]][resource] = presence
            }
        }

        // XEP-0153: Check for vcard-temp:x:update element
        if let vcardUpdate,
           presence.presenceType == nil,
           // Only process if <photo> child is present
           // Missing <photo> means "not ready to advertise" — skip
           vcardUpdate.child(named: "photo") != nil {
            let hash = vcardUpdate.childText(named: "photo")
            let photoHash = (hash?.isEmpty == true) ? nil : hash
            context?.emitEvent(.vcardAvatarHashReceived(from: from, hash: photoHash))
        }

        context?.emitEvent(.presenceUpdated(from: from, presence: presence))
    }

    // MARK: - Public API

    /// Sets the own avatar hash for inclusion in outgoing presence broadcasts (XEP-0153). `nil` advertises
    /// that there is no avatar; until the first call, presence advertises neither.
    public func setOwnAvatarHash(_ hash: String?) {
        state.withLock { $0.ownAvatar = .known(hash: hash) }
    }

    /// Stops advertising the own avatar until ``setOwnAvatarHash(_:)`` gives the hash of a freshly read vCard. XEP-0153
    /// §4.4 asks for this reset before that read.
    public func resetOwnAvatarHash() {
        state.withLock { $0.ownAvatar = .notReady }
    }

    /// Seeds the module of the client that resumes this stream. It passes on an own avatar this module was handed but
    /// has not applied yet, so a resume that drops before its session is established loses nothing.
    public var resumeState: PresenceResumeState {
        state.withLock { PresenceResumeState(ownAvatar: $0.resumedAvatar ?? $0.ownAvatar, resourcesWithoutAvatarUpdate: $0.resourcesWithoutAvatarUpdate) }
    }

    /// Whether another resource of the account without vCard avatar support is online, so presence advertises no
    /// avatar hash.
    public var withholdsOwnAvatar: Bool {
        state.withLock { !$0.resourcesWithoutAvatarUpdate.isEmpty }
    }

    /// Adds what every available presence carries: entity caps (XEP-0115, XEP-0390) and the XEP-0153 update element.
    public func decorate(_ presence: inout XMPPPresence) {
        for element in capsModule?.capsElements() ?? [] {
            presence.element.addChild(element)
        }
        var x = XMLElement(name: "x", namespace: XMPPNamespaces.vcardAvatarUpdate)
        switch state.withLock({ $0.ownAvatar }) {
        case .notReady:
            break
        case .known where withholdsOwnAvatar:
            break
        case let .known(hash):
            var photo = XMLElement(name: "photo")
            if let hash {
                photo.addText(hash)
            }
            x.addChild(photo)
        }
        presence.element.addChild(x)
    }

    /// Returns all known presences for a bare JID (one per resource).
    public func presences(for bareJID: BareJID) -> [XMPPPresence] {
        state.withLock { state in
            guard let resources = state.presences[bareJID] else { return [] }
            return Array(resources.values)
        }
    }

    /// Broadcasts a presence update to all contacts. `onAccepted` runs once the client has taken the presence for its
    /// session, as for `ModuleContext.sendStanza`.
    public func broadcastPresence(
        show: XMPPPresence.Show? = nil, status: String? = nil, priority: Int? = nil, onAccepted: ModuleContext.StanzaAcceptanceHandler? = nil
    ) async throws {
        guard let context = state.withLock({ $0.context }) else { return }
        var presence = XMPPPresence()
        presence.show = show
        presence.status = status
        if let priority { presence.priority = priority }
        decorate(&presence)
        try await context.sendStanza(presence, onAccepted: onAccepted)
    }

    /// Sends a directed presence to a specific JID.
    public func sendDirectedPresence(to jid: JID, show: XMPPPresence.Show? = nil, status: String? = nil, priority: Int? = nil) async throws {
        guard let context = state.withLock({ $0.context }) else { return }
        var presence = XMPPPresence(to: jid)
        presence.show = show
        presence.status = status
        if let priority { presence.priority = priority }
        decorate(&presence)
        try await context.sendStanza(presence)
    }

    /// The resource of `jid` when it is another resource of the account, not the one this session is bound to.
    private func otherOwnResource(_ jid: JID, connectedJID: FullJID?) -> String? {
        guard case let .full(fullJID) = jid, let connectedJID, fullJID.bareJID == connectedJID.bareJID, fullJID != connectedJID else { return nil }
        return fullJID.resourcePart
    }

    /// Handles subscription-related presence types. Returns `true` if the presence was handled.
    @discardableResult
    private func handleSubscriptionPresence(from: JID, type: XMPPPresence.PresenceType?, context: ModuleContext?) -> Bool? {
        switch type {
        case .subscribe:
            log.info("Received a subscription request")
            log.debug("The subscription request is from \(from)")
            context?.emitEvent(.presenceSubscriptionRequest(from: from.bareJID))
            return true
        case .subscribed:
            log.info("A subscription was approved")
            log.debug("The subscription was approved by \(from)")
            context?.emitEvent(.presenceSubscriptionApproved(from: from.bareJID))
            return true
        case .unsubscribed:
            log.info("A subscription was revoked")
            log.debug("The subscription was revoked by \(from)")
            context?.emitEvent(.presenceSubscriptionRevoked(from: from.bareJID))
            return true
        case .unsubscribe, .probe, .error:
            // Server handles unsubscribe/probe; no client event needed
            return true
        case .unavailable, nil:
            return nil
        }
    }
}
