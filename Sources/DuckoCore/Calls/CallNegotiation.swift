import DuckoXMPP
import Logging

private let log = Logger(label: "im.ducko.core.calls")

/// Negotiates the media of one call: the only owner of what both sides agreed on and of the change under way. It carries
/// descriptions and candidates between the engine and the call's Jingle session.
///
/// Everything that arrives is worked through in order, and an event waits until the engine is done with the one before it.
/// So a request of the peer that comes while the engine works on an own change meets that change as it then stands.
/// `close()`, `hide(_:)` and the first frame of a peer's video do not wait.
@MainActor
final class CallNegotiation {
    /// An own restart of ICE, from the request to the peer's new credentials.
    struct Restart {
        let requestID: String
        /// The own description with the new credentials.
        let local: JingleCallDescription
        /// The own new candidates found before the peer agreed.
        var heldCandidates: [JingleTransportUpdate] = []
        /// Runs from the peer's result on, and ends the wait for its credentials.
        var deadline: Task<Void, Never>?

        var isAccepted: Bool {
            deadline != nil
        }
    }

    /// How many candidates, and how many requests while the engine is busy, a peer can have waiting here.
    private static let waitingLimit = 256
    /// How long the peer may take to name its credentials after it agreed to a restart.
    static let answerLimit: Duration = .seconds(30)

    let callID: String
    let sessions: JingleCallSessions
    let media: any CallMediaSession
    let sleep: @Sendable (Duration) async throws -> Void
    /// Reports that the call cannot go on, with the reason to tell the peer. Nothing more happens here afterwards.
    private let onFailure: (CallEndReason) -> Void
    /// Whether the peer's device is known to show a camera and a screen next to each other.
    private let takesTwoVideos: () -> Bool
    /// Asks for servers in the place of those whose credentials have expired. Nil when they still hold or nobody answers.
    let freshNetwork: () async -> CallNetworkAccess?
    /// Reports what became of the call's pictures.
    let onVideoChange: (CallVideoChange) -> Void

    private var steps: [@MainActor () async -> Void] = []
    private(set) var isWorking = false
    private var waitingRequestCount = 0
    private(set) var isClosed = false
    /// Whether the call ever got a Jingle session, which may be over by now.
    private(set) var hadSession = false

    /// The own offer that began the call, on the side that placed it.
    private var ownOffer: JingleCallDescription?
    var agreement: CallAgreement?
    var restart: Restart?
    /// Candidates of the peer from before its description.
    private var earlyCandidates: [JingleTransportUpdate] = []
    /// The peer's credentials that later ones replaced, the oldest first.
    private(set) var replacedCredentials: [JingleICETransport.Credentials] = []
    /// Whether no own candidate has told the peer yet which credentials answer its restart. An own restart would be taken
    /// for that answer.
    var owesAnswer = false
    /// Whether an own restart was given up that the peer may have agreed to, so that its answer may still come.
    var mayGetLateAnswer = false

    // MARK: Video

    /// The videos of the session that this side takes part in.
    var videos: [CallVideo] = []
    /// The own video the peer has not taken yet.
    var addition: VideoAddition?
    /// The peer's videos that wait until the engine is done with an own restart.
    var arrivingVideos: [ArrivingVideo] = []
    /// What the user wants the peer to see. Only `show(_:as:replacingCamera:)` adds a picture, and only `hide(_:)` and
    /// `close()` take one away.
    var ownPictures: [CallVideoKind: OwnPicture] = [:]
    /// Whether the screen takes the camera's place in the one video there is. Decided when the user shares, so that it does
    /// not move to another video meanwhile.
    var isCameraReplaced = false
    /// The videos whose pictures the user sees now.
    var peerPictureNames: Set<String> = []
    /// Whether the peer was once known to take two videos. Its device stays the same for the whole session.
    private var hasTwoVideos = false

    var role: JingleParty {
        ownOffer == nil ? .responder : .initiator
    }

    /// How many videos the call has at most, one of each kind. A device that did not say that it shows two gets one.
    var videoLimit: Int {
        hasTwoVideos = hasTwoVideos || takesTwoVideos()
        return hasTwoVideos ? 2 : 1
    }

    init(
        callID: String, sessions: JingleCallSessions, media: any CallMediaSession,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        takesTwoVideos: @escaping () -> Bool = { false }, freshNetwork: @escaping () async -> CallNetworkAccess? = { nil },
        onVideoChange: @escaping (CallVideoChange) -> Void = { _ in }, onFailure: @escaping (CallEndReason) -> Void
    ) {
        self.callID = callID
        self.sessions = sessions
        self.media = media
        self.sleep = sleep
        self.takesTwoVideos = takesTwoVideos
        self.freshNetwork = freshNetwork
        self.onVideoChange = onVideoChange
        self.onFailure = onFailure
    }

    // MARK: - What Happens to the Call

    /// Tells the engine how the peer may be reached. Comes before everything else, and again with fresh credentials before
    /// a restart of ICE, which then still tries with the old ones when the engine refuses these.
    func useNetwork(_ access: CallNetworkAccess) {
        enqueue { [self] in await use(access) }
    }

    func use(_ access: CallNetworkAccess) async {
        do {
            try await media.useNetwork(access)
        } catch {
            guard !isClosed, agreement != nil else { return fail(error) }
            log.debug("The engine refused new servers: \(error), sid: \(callID)")
        }
    }

    /// Offers the call to `peer`, the device that answered it. `policy` decides which of the own addresses it may learn.
    func offer(to peer: FullJID, policy: JingleCandidatePolicy) {
        enqueue { [self] in await sendOffer(to: peer, policy: policy) }
    }

    /// Takes every event of the call's Jingle session, in the order they arrive.
    func receive(_ event: CallSessionEvent) {
        switch event {
        case let .offered(_, _, offer):
            hadSession = true
            enqueue { [self] in await answer(offer) }
        case let .accepted(_, answer):
            enqueue { [self] in await complete(with: answer) }
        case let .requested(request):
            receive(request)
        case let .answered(_, requestID, outcome):
            enqueue { [self] in
                await settleRestart(requestID, as: outcome)
                await settleVideo(requestID, as: outcome)
            }
        case let .muteChanged(_, isMuted, contentName):
            enqueue { [self] in changeMute(to: isMuted, of: contentName) }
        case .ended:
            close()
        }
    }

    /// Takes every candidate the engine finds.
    func receive(_ candidate: CallICECandidate) {
        enqueue { [self] in send(candidate) }
    }

    /// Restarts ICE to find a new path to the peer. Does nothing while a restart by either side is under way, before the
    /// call is negotiated, and with a peer that cannot restart.
    func restartICE() {
        enqueue { [self] in await requestRestart() }
    }

    /// Ends the negotiation at once, whatever the engine is doing, and never touches the engine again. Closing the media is
    /// up to the caller.
    func close() {
        isClosed = true
        steps = []
        restart?.deadline?.cancel()
        restart = nil
        earlyCandidates = []
        ownPictures = [:]
    }

    // MARK: - One Step at a Time

    func enqueue(_ step: @escaping @MainActor () async -> Void) {
        guard !isClosed else { return }
        steps.append(step)
        guard !isWorking else { return }
        isWorking = true
        Task {
            while !steps.isEmpty {
                await steps.removeFirst()()
                await carryOutVideo()
            }
            isWorking = false
        }
    }

    private func receive(_ request: JingleChangeRequest) {
        guard waitingRequestCount < Self.waitingLimit else {
            sessions.refuse(request, with: .unsupported)
            return
        }
        waitingRequestCount += 1
        enqueue { [self] in
            waitingRequestCount -= 1
            await process(request)
        }
    }

    func fail(_ error: any Error) {
        guard !isClosed else { return }
        log.debug("The negotiation of a call failed: \(error), sid: \(callID)")
        end(because: CallEndReason((error as? JingleCallError)?.endCondition ?? .mediaError))
    }

    func end(because reason: CallEndReason) {
        close()
        onFailure(reason)
    }

    // MARK: - Offer and Answer

    private func sendOffer(to peer: FullJID, policy: JingleCandidatePolicy) async {
        do {
            let sdp = try await media.makeOffer(restartingICE: false)
            guard !isClosed else { return }
            let offer = try JingleCallDescription(offer: sdp, author: .initiator)
            try sessions.startSession(callID, with: peer, offering: offer, policy: policy)
            ownOffer = offer
            hadSession = true
        } catch {
            fail(error)
        }
    }

    private func answer(_ received: JingleCallDescription) async {
        do {
            let offered = received.contents.filter { $0.description.media == .video }
            let ofEachKind = offered.enumerated().filter { index, video in !offered[..<index].contains { $0.kind == video.kind } }.map(\.element)
            let videoNames = ofEachKind.prefix(videoLimit).map(\.name)
            let offer = try received.withOneAudio(videoNames: videoNames)
            try await media.apply(offer: offer.sdp(accepted: nil))
            guard !isClosed else { return }
            let sdp = try await media.makeAnswer()
            guard !isClosed else { return }
            let answer = try JingleCallDescription(answer: sdp, to: offer)
            agreement = try CallAgreement(offer: offer, answer: answer, author: .responder)
            try sessions.acceptSession(callID, with: answer.changingContents { content in
                guard videoNames.contains(content.name), let offered = received.content(named: content.name) else { return }
                content.senders = offered.senders
                content.categories = offered.categories
            })
            for content in received.contents where videoNames.contains(content.name) {
                begin(CallVideo(content: content, asPeerHasIt: content))
            }
        } catch {
            fail(error)
        }
    }

    private func complete(with received: JingleCallDescription) async {
        guard let ownOffer, agreement == nil else { return }
        do {
            let answer = try received.inOrder(of: ownOffer)
            let agreement = try CallAgreement(offer: ownOffer, answer: answer, author: .initiator)
            try await media.apply(answer: agreement.remoteAnswer())
            guard !isClosed else { return }
            self.agreement = agreement
            let candidates = earlyCandidates
            earlyCandidates = []
            await add(candidates)
        } catch {
            fail(error)
        }
    }

    // MARK: - Own Candidates

    /// Sends a candidate, unless the peer has yet to agree to its credentials, or the engine found it for ones that are no
    /// longer in use.
    private func send(_ candidate: CallICECandidate) {
        guard let found = JingleICECandidate(sdp: candidate.line), agreement?.names.contains(candidate.contentName) != false
            || addition?.name == candidate.contentName else { return }
        if let update = restart?.local.content(named: candidate.contentName)?.announcing(found) {
            if restart?.isAccepted == true {
                sessions.sendCandidates(update, of: callID)
            } else {
                restart?.heldCandidates.append(update)
            }
        } else if let update = own(candidate.contentName)?.announcing(found) {
            sessions.sendCandidates(update, of: callID)
            owesAnswer = false
        }
    }

    private func own(_ contentName: String) -> JingleRTPContent? {
        addition?.name == contentName ? addition?.content : (agreement?.local ?? ownOffer)?.content(named: contentName)
    }

    // MARK: - Requests of the Peer

    private func process(_ request: JingleChangeRequest) async {
        switch request.change {
        case let .transports(updates): await take(updates, from: request)
        case let .add(contents): await takeAdded(contents, from: request)
        case let .accept(contents): await takeAccepted(contents, from: request)
        case let .reject(names): await takeRejected(names, from: request)
        case let .modify(senders): takeModified(senders, from: request)
        case let .remove(names): await takeRemoved(names, from: request)
        }
    }

    private func take(_ updates: [JingleTransportUpdate], from request: JingleChangeRequest) async {
        guard let agreement else {
            guard let ownOffer, updates.contains(where: { ownOffer.content(named: $0.name) != nil }) else {
                sessions.refuse(request, with: .unknownContent)
                return
            }
            sessions.accept(request)
            Self.keep(updates.filter { ownOffer.content(named: $0.name) != nil }, in: &earlyCandidates)
            return
        }
        let early = updates.filter { $0.name == addition?.name }
        let updates = updates.filter { agreement.names.contains($0.name) }
        if !early.isEmpty { Self.keep(early, in: &addition!.earlyCandidates) }
        let new = Set(updates.compactMap(\.transport.credentials)).subtracting(agreement.remote.credentials + replacedCredentials)
        if early.isEmpty, updates.isEmpty {
            sessions.refuse(request, with: .unknownContent)
        } else if new.isEmpty {
            sessions.accept(request)
            await add(updates)
        } else if new.count == 1, let credentials = new.first, agreement.allowsRestart {
            await take(credentials, from: request, updates: updates)
        } else {
            sessions.refuse(request, with: .unsupported)
        }
    }

    /// Keeps candidates for a content the engine does not know the peer's side of yet.
    private static func keep(_ updates: [JingleTransportUpdate], in kept: inout [JingleTransportUpdate]) {
        let count = (kept + updates).reduce(0) { $0 + max($1.transport.candidates.count, 1) }
        if count <= waitingLimit { kept += updates }
    }

    /// Hands the engine the candidates that belong to the peer's current credentials. Any other would make it look for the
    /// peer where it no longer is.
    func add(_ updates: [JingleTransportUpdate]) async {
        guard let current = agreement?.remote.credentials else { return }
        for update in updates where update.transport.credentials.map(current.contains) ?? true {
            for line in update.candidateLines {
                guard !isClosed else { return }
                do {
                    try await media.addCandidate(CallICECandidate(contentName: update.name, line: line))
                } catch {
                    log.debug("The engine refused a candidate: \(error), sid: \(callID)")
                }
            }
        }
    }

    func replace(_ credentials: [JingleICETransport.Credentials]) {
        replacedCredentials += credentials.filter { !replacedCredentials.contains($0) }
        replacedCredentials.removeFirst(max(0, replacedCredentials.count - 16))
    }
}

private extension JingleCallDescription {
    /// The offer as this side takes it: with its first audio and the videos `videoNames`, those both ways, and the rest
    /// inactive. The answer has to keep the other contents, since Conversations ends a call whose accept names other media
    /// than its offer.
    func withOneAudio(videoNames: [String]) throws -> JingleCallDescription {
        let audio = contents.first { $0.description.media == .audio }?.name
        return try changingContents { content in
            if videoNames.contains(content.name) {
                content.senders = .both
            } else if content.name != audio {
                content.senders = .none
            }
        }
    }
}
