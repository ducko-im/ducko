import DuckoXMPP
import Foundation

/// Keeps what each of a contact's online sessions can do, which decides where a file sent directly goes and whether the
/// contact can be called. A session's verified capabilities tell; a session without them is asked until it answers. The
/// answer is kept for as long as the session is known to be online.
@MainActor @Observable
final class ContactFeatureResolver {
    /// The most sessions of one contact a single refresh asks. The contact chooses how many sessions to announce, and
    /// every question is a stanza this account sends.
    private static let maxSessionsAsked = 8

    private struct Question: Hashable {
        let accountID: UUID
        let session: FullJID
    }

    /// The features each asked session answered with. A session that has not answered yet is absent, and one that answered
    /// with an error has none.
    private var featuresByAccount: [UUID: [FullJID: Set<String>]] = [:]

    /// The questions still waiting for their answer. A refresh started meanwhile waits for them as well and does not
    /// send them again, and an answer counts only while its question is still here.
    private var asking: [Question: Task<Set<String>?, Never>] = [:]

    weak var accountService: AccountService?
    weak var chatService: ChatService?
    weak var presenceService: PresenceService?

    // MARK: - What the Answers Tell

    /// The session a direct transfer to `jid` goes to, from the answers received so far: the one the contact last
    /// wrote from when it takes direct transfers, else the session the contact shows first among those that do.
    func directTransferTarget(for jid: BareJID, accountID: UUID) -> FullJID? {
        Self.chooseSession(
            among: sessions(of: jid, accountID: accountID),
            lockedResource: chatService?.lockedResource(for: jid, accountID: accountID)
        ) { features(of: $0, accountID: accountID)?.contains(XMPPNamespaces.jingleFileTransfer) == true }
    }

    /// `sessions` come in the order the contact shows them.
    static func chooseSession(among sessions: [FullJID], lockedResource: String?, supports: (FullJID) -> Bool) -> FullJID? {
        let capable = sessions.filter(supports)
        return capable.first { $0.resourcePart == lockedResource } ?? capable.first
    }

    /// Whether a session of `jid` is known to take calls. A call rings on all of them, so which one does not matter.
    func takesCalls(_ jid: BareJID, accountID: UUID) -> Bool {
        sessions(of: jid, accountID: accountID).contains { session in
            features(of: session, accountID: accountID).map(Self.takesCalls) == true
        }
    }

    /// Whether an app with `features` can take a call: one with audio, over ICE, encrypted with DTLS.
    static func takesCalls(_ features: Set<String>) -> Bool {
        features.isSuperset(of: [XMPPNamespaces.jingleRTPAudio, XMPPNamespaces.jingleICEUDP, XMPPNamespaces.jingleDTLS])
    }

    /// Whether `session` takes video in calls, or `nil` while it has not told.
    func takesVideo(_ session: FullJID, accountID: UUID) -> Bool? {
        features(of: session, accountID: accountID)?.contains(XMPPNamespaces.jingleRTPVideo)
    }

    /// Whether `session` is known to show a camera and a screen next to each other in calls.
    func takesTwoVideos(_ session: FullJID, accountID: UUID) -> Bool {
        features(of: session, accountID: accountID)?.contains(XMPPNamespaces.twoVideos) == true
    }

    /// The features `session` has, or `nil` while they are unknown. Verified capabilities count as soon as they are in,
    /// without a refresh.
    private func features(of session: FullJID, accountID: UUID) -> Set<String>? {
        featuresByAccount[accountID]?[session] ?? accountService?.capsModule(for: accountID)?.features(of: .full(session))
    }

    // MARK: - Asking

    /// Takes the answer of the online sessions of `jid` whose capabilities are verified, then asks those that have no
    /// answer on record and no question on its way, up to `maxSessionsAsked`, in the order the contact shows them.
    /// Returns once every question on its way to one of them has been answered or has gone unanswered.
    func refresh(for jid: BareJID, accountID: UUID) async {
        guard let client = accountService?.connectedClient(for: accountID),
              let disco = await client.module(ofType: ServiceDiscoveryModule.self) else { return }
        let caps = accountService?.capsModule(for: accountID)
        // Chosen only now, with nothing suspending before the questions are on record: two refreshes at once would
        // otherwise both find the same sessions unasked.
        let online = sessions(of: jid, accountID: accountID)
        for session in online where featuresByAccount[accountID]?[session] == nil
            && asking[Question(accountID: accountID, session: session)] == nil {
            if let features = caps?.features(of: .full(session)) {
                featuresByAccount[accountID, default: [:]][session] = features
            }
        }
        let unanswered = online.filter { featuresByAccount[accountID]?[$0] == nil }
        let unasked = unanswered.filter { asking[Question(accountID: accountID, session: $0)] == nil }
        for session in unasked.prefix(Self.maxSessionsAsked) {
            // Asked in a task of its own, which a cancelled caller does not end, so a caller that restarts on every
            // presence change does not drop and resend the questions in flight.
            asking[Question(accountID: accountID, session: session)] = Task { await Self.features(of: session, asking: disco) }
        }
        // Every question on its way to one of the sessions is waited for, this refresh's own or an earlier one's, and
        // each answer is taken as it comes in, so a silent session does not hold back the others.
        let waiting = unanswered.compactMap { session in
            asking[Question(accountID: accountID, session: session)].map { (session, $0) }
        }
        await withTaskGroup(of: (FullJID, Task<Set<String>?, Never>, Set<String>?).self) { group in
            for (session, question) in waiting {
                group.addTask { await (session, question, question.value) }
            }
            for await (session, question, features) in group {
                let key = Question(accountID: accountID, session: session)
                // A session that went offline while it was being asked had its question dropped: the answer may not
                // hold for whatever comes back under its name. And another refresh waiting on the same question may
                // have taken the answer already.
                guard asking[key] == question else { continue }
                asking[key] = nil
                guard let features, sessions(of: jid, accountID: accountID).contains(session) else { continue }
                featuresByAccount[accountID, default: [:]][session] = features
            }
        }
    }

    /// `nil` when the session gave no answer, which does not mean that it can do nothing: it is asked again on a later
    /// refresh.
    private nonisolated static func features(of session: FullJID, asking disco: ServiceDiscoveryModule) async -> Set<String>? {
        do {
            return try await disco.queryInfo(for: .full(session)).features
        } catch is XMPPStanzaError {
            // A session that answers with an error can do nothing that is asked about here.
            return []
        } catch {
            return nil
        }
    }

    // MARK: - Forgetting

    /// A session that went offline may come back as a different app under the same resource.
    func forget(_ session: FullJID, accountID: UUID) {
        featuresByAccount[accountID]?.removeValue(forKey: session)
        asking[Question(accountID: accountID, session: session)] = nil
    }

    func forgetContact(_ jid: BareJID, accountID: UUID) {
        featuresByAccount[accountID] = featuresByAccount[accountID]?.filter { $0.key.bareJID != jid }
        asking = asking.filter { $0.key.accountID != accountID || $0.key.session.bareJID != jid }
    }

    func forgetAccount(_ accountID: UUID) {
        featuresByAccount.removeValue(forKey: accountID)
        asking = asking.filter { $0.key.accountID != accountID }
    }

    private func sessions(of jid: BareJID, accountID: UUID) -> [FullJID] {
        (presenceService?.onlineResources(of: jid, accountID: accountID) ?? [])
            .compactMap { FullJID(bareJID: jid, resourcePart: $0) }
    }
}
