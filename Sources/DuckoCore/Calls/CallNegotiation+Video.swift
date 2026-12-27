import DuckoXMPP
import Logging

private let log = Logger(label: "im.ducko.core.calls")

/// What became of a call's pictures.
enum CallVideoChange {
    /// Both sides agreed on a video, in which either may send.
    case agreed
    /// The peer can see the camera or the screen from now on.
    case shown(CallVideoKind)
    /// The camera or the screen must not be shown any longer. Whoever turned it on turns it off.
    case refused(CallVideoKind, CallVideoRefusal)
    /// The peer's picture of its camera or its screen began, or ended with `nil`.
    case peerPicture(CallVideoKind, (any CallPicture)?)
}

/// The user's camera or screen, for as long as they want the peer to see it.
struct OwnPicture {
    let picture: any CallPicture
    /// The video that shows it now.
    var contentName: String?
}

/// A video both sides agreed on. This side never removes it, and only what is sent in it comes and goes. It ends when the
/// peer takes it away or refuses it.
struct CallVideo {
    /// Tells the peer which content is meant, with the creator it named.
    let content: JingleRTPContent
    /// What the peer shows in it, by the category it gave. That can differ from `kind`, since a video for one of them alone can
    /// also carry the other.
    let peerKind: CallVideoKind
    /// Who may send.
    var senders: JingleContentSenders
    var isMutedByPeer = false
    /// Whether the peer was told that this side sends or that it does not.
    var toldSending: Bool?
    /// The own content-accept without a reply.
    var acceptanceID: String?
    /// The own request to let both sides send, without a reply.
    var wideningID: String?

    /// `description` is what the peer wrote about it.
    init(content: JingleRTPContent, asPeerHasIt description: JingleRTPContent) {
        self.content = content
        self.peerKind = description.kind
        self.senders = description.senders
    }

    var name: String {
        content.name
    }

    var kind: CallVideoKind {
        content.kind
    }
}

/// A video this side offered to add.
struct VideoAddition {
    let requestID: String
    var content: JingleRTPContent
    /// The complete bundle it was offered with.
    let bundle: JingleBundle?
    /// Whether the engine's offer is open. A restart of ICE needs the engine, which then takes the video as unused until the
    /// peer answers.
    var isOpenInEngine = true
    /// The peer's answer, while the engine is busy with an own restart.
    var answer: JingleRTPContent?
    /// Candidates of the peer from before its answer.
    var earlyCandidates: [JingleTransportUpdate] = []

    var name: String {
        content.name
    }

    var kind: CallVideoKind {
        content.kind
    }
}

/// A video the peer added, which the engine does not know yet.
struct ArrivingVideo {
    var content: JingleRTPContent
    let isBundled: Bool
}

extension JingleRTPContent {
    /// Whatever does not say that it is a screen counts as a camera.
    var kind: CallVideoKind {
        categories.contains(.slides) ? .screen : .camera
    }
}

private extension CallVideoKind {
    var category: JingleContentCategory {
        switch self {
        case .camera: .speaker
        case .screen: .slides
        }
    }
}

/// The videos of a call: one for the camera and one for the screen of either side with a peer that takes two, and otherwise
/// one for both. Each is negotiated once, for both sides to send in, and this side never removes one. Turning a camera on or
/// off changes nothing about it, so that can neither collide with the peer's camera nor wait for an answer.
extension CallNegotiation {
    // MARK: - The Own Camera and Screen

    /// Shows the peer the picture of the camera or the screen as soon as a video allows it, and adds one when there is none.
    /// With `replacingCamera` a screen goes on in the one video there is, in the place of the camera, which returns once the
    /// screen is withdrawn.
    func show(_ picture: any CallPicture, as kind: CallVideoKind, replacingCamera: Bool = false) {
        guard !isClosed else { return }
        hide(kind)
        ownPictures[kind] = OwnPicture(picture: picture)
        if kind == .screen { isCameraReplaced = replacingCamera || videoLimit == 1 }
        enqueue {}
    }

    /// Withdraws a picture at once, whatever the engine and the peer are doing. A video that is still being added stays, and
    /// shows nothing. A camera that the screen replaced is back in the same moment.
    func hide(_ kind: CallVideoKind) {
        let hidden = ownPictures.removeValue(forKey: kind)
        if kind == .screen { isCameraReplaced = false }
        guard !isClosed, hidden?.contentName != nil else { return }
        media.hide(kind)
        switch kind {
        case .camera: tellPeer()
        case .screen: showPictures()
        }
    }

    /// Whether camera and screen share one video now.
    private var hasOneVideo: Bool {
        videoLimit == 1 || isCameraReplaced
    }

    /// The video for the own picture of `kind`, if there is one.
    private func videoIndex(for kind: CallVideoKind) -> Int? {
        hasOneVideo ? videos.indices.first : videos.firstIndex { $0.kind == kind }
    }

    /// Whether the user wants the peer to see the picture of `kind`, now or once the screen is withdrawn.
    private func isWanted(_ kind: CallVideoKind) -> Bool {
        ownPictures[kind] != nil
    }

    /// Whether the picture of `kind` is wanted now, and not a camera's behind the screen.
    private func isWantedNow(_ kind: CallVideoKind) -> Bool {
        isWanted(kind) && !(kind == .camera && isCameraReplaced)
    }

    private func isShowing(in contentName: String) -> Bool {
        ownPictures.values.contains { $0.contentName == contentName }
    }

    /// Takes away what the user wants to show in a video for `kind`, since the peer cannot see it there. The camera goes first,
    /// so that it does not take the place of the screen.
    private func refuse(_ kind: CallVideoKind, _ refusal: CallVideoRefusal) {
        let kinds: [CallVideoKind] = hasOneVideo ? [.camera, .screen] : [kind]
        for kind in kinds where isWanted(kind) {
            hide(kind)
            onVideoChange(.refused(kind, refusal))
        }
    }

    /// Takes away what the user wants to show once a video that was to be added for `kind` comes to nothing. The user can have
    /// withdrawn that picture meanwhile and turned the other one on, which then gets an offer of its own.
    private func refuseAddition(for kind: CallVideoKind, _ refusal: CallVideoRefusal) {
        if isWanted(kind) { refuse(kind, refusal) }
    }

    /// Does what waited for the engine or the peer, as far as it can be done now.
    func carryOutVideo() async {
        guard !isClosed, agreement != nil else { return }
        if restart == nil {
            if let answer = addition?.answer { await completeAddition(with: answer) }
            while !isClosed, !arrivingVideos.isEmpty {
                await join(arrivingVideos.removeFirst())
            }
        }
        showPictures()
        for kind in CallVideoKind.allCases.reversed() {
            await requestVideo(for: kind)
        }
    }

    /// Shows the camera and the screen where the peer takes them already, and tells it where this side sends.
    private func showPictures() {
        guard !isClosed else { return }
        for kind in CallVideoKind.allCases.reversed() where isWantedNow(kind) {
            guard let own = ownPictures[kind], own.contentName == nil, let name = openVideoName(for: kind) else { continue }
            if kind == .screen, ownPictures[.camera]?.contentName == name {
                ownPictures[.camera]?.contentName = nil
                media.hide(.camera)
            }
            ownPictures[kind]?.contentName = name
            media.show(own.picture, as: kind, in: name)
            onVideoChange(.shown(kind))
        }
        tellPeer()
    }

    /// The video for the own picture of `kind` once this side may send in it.
    private func openVideoName(for kind: CallVideoKind) -> String? {
        videoIndex(for: kind).flatMap { videos[$0].senders.includes(role) ? videos[$0].name : nil }
    }

    /// Asks the peer for a video in which the picture of `kind` can be shown, when there is none and nothing else is under way.
    private func requestVideo(for kind: CallVideoKind) async {
        guard !isClosed, isWantedNow(kind) else { return }
        guard let index = videoIndex(for: kind) else {
            if addition == nil, arrivingVideos.isEmpty, restart == nil { await addVideo(for: kind) }
            return
        }
        guard !videos[index].senders.includes(role), videos[index].wideningID == nil else { return }
        // Only the peer sends here, as in a video Dino adds.
        guard let requestID = sessions.modifyContent(videos[index].content, to: .both, of: callID) else { return refuse(kind, .signallingLost) }
        videos[index].wideningID = requestID
    }

    /// Tells the peer in which videos this side sends or not, where that is news.
    private func tellPeer() {
        for index in videos.indices where videos[index].senders.includes(role) {
            let isSending = isShowing(in: videos[index].name)
            guard videos[index].toldSending != isSending else { continue }
            videos[index].toldSending = isSending
            sessions.tellMuted(!isSending, videos[index].content, of: callID)
        }
    }

    // MARK: - Adding a Video

    private func addVideo(for kind: CallVideoKind) async {
        guard let agreement else { return }
        do {
            let unusedName = agreement.unusedVideoName
            try await media.addVideo(for: kind, inPlaceOf: unusedName)
            guard !isClosed else { return }
            let sdp = try await media.makeOffer(restartingICE: false)
            guard !isClosed else { return }
            let offer = try JingleCallDescription(offer: sdp, author: role)
            let added = offer.contents.first { $0.name == unusedName || agreement.local.content(named: $0.name) == nil }
            guard var content = added, content.description.media == .video else { throw JingleCallError.malformed }
            content.categories = [kind.category]
            let bundle = try agreement.bundle(adding: content.name)
            let contents = try JingleCallDescription(author: role, contents: [content], bundle: bundle)
            guard isWanted(kind) else { return try await media.rollBack() }
            guard let requestID = try sessions.addContents(contents, to: callID) else {
                try await media.rollBack()
                return refuseAddition(for: kind, .signallingLost)
            }
            addition = VideoAddition(requestID: requestID, content: content, bundle: bundle)
        } catch {
            guard !isClosed else { return }
            log.debug("A video could not be added: \(error), sid: \(callID)")
            try? await media.rollBack()
            refuseAddition(for: kind, .unusable)
        }
    }

    func takeAccepted(_ contents: JingleCallDescription, from request: JingleChangeRequest) async {
        guard let addition, addition.answer == nil, contents.contents.map(\.name) == [addition.name],
              let answer = contents.contents.first, answer.description.media == .video,
              isFitting(contents.bundle, for: answer, answering: addition.bundle) else {
            sessions.refuse(request, with: .malformed)
            return
        }
        if restart == nil {
            await completeAddition(with: answer, from: request)
        } else {
            sessions.accept(request)
            self.addition?.answer = answer
        }
    }

    /// Whether the peer's `bundle` is the one it was `offered`, where contents that left since may be missing. Without an offered
    /// one, `answer` has to bring a transport of its own.
    private func isFitting(_ bundle: JingleBundle?, for answer: JingleRTPContent, answering offered: JingleBundle?) -> Bool {
        guard let offered, let needed = try? agreement?.bundle(adding: answer.name) else {
            return !answer.transport.fingerprints.isEmpty && answer.transport.credentials != nil && answer.transport.setup != nil
        }
        return bundle.map { Set($0.names).isSuperset(of: needed.names) && Set($0.names).isSubset(of: offered.names) } == true
    }

    private func completeAddition(with answer: JingleRTPContent, from request: JingleChangeRequest? = nil) async {
        guard let addition else { return }
        do {
            try await agree(on: addition, answeredBy: answer)
        } catch {
            guard !isClosed else { return }
            log.debug("The engine refused the answer to a video: \(error), sid: \(callID)")
            self.addition?.answer = nil
            if let request {
                sessions.refuse(request, with: .malformed)
            } else {
                // The peer believes that it was taken, so nothing better can come.
                await withdrawAddition()
                refuseAddition(for: addition.kind, .unusable)
            }
            return
        }
        self.addition = nil
        if let request { sessions.accept(request) }
        begin(CallVideo(content: addition.content, asPeerHasIt: answer))
        await add([JingleTransportUpdate(for: answer, candidates: answer.transport.candidates)] + addition.earlyCandidates)
    }

    /// Gives the engine the peer's answer. One that came after the engine had to set the video aside takes another round, of
    /// which the peer sees nothing. When it throws, nothing has changed.
    private func agree(on addition: VideoAddition, answeredBy answer: JingleRTPContent) async throws {
        let isBundled = addition.bundle != nil
        let round = addition.isOpenInEngine ? nil : try await media.makeOffer(restartingICE: false)
        do {
            guard !isClosed, var agreement else { throw CancellationError() }
            let own = try round.flatMap { try JingleCallDescription(offer: $0, author: role).content(named: addition.name) } ?? addition.content
            try agreement.add(own: own, peer: agreement.fitting(answer, isBundled: isBundled), isBundled: isBundled)
            try await media.apply(answer: agreement.remoteAnswer())
            guard !isClosed else { throw CancellationError() }
            self.agreement = agreement
        } catch {
            if round != nil, !isClosed {
                do { try await media.rollBack() } catch { fail(error) }
            }
            throw error
        }
    }

    /// Ends the engine's open offer of a video, so that it can take another description.
    func setAdditionAside() async {
        guard let addition, addition.isOpenInEngine, var agreement else { return }
        do {
            try agreement.setAside(addition.content)
            try await media.apply(answer: agreement.remoteAnswer())
            guard !isClosed else { return }
            self.agreement = agreement
            self.addition?.isOpenInEngine = false
        } catch {
            guard !isClosed else { return }
            log.debug("The engine refused to set a video aside: \(error), sid: \(callID)")
            await withdrawAddition()
            refuseAddition(for: addition.kind, .unusable)
        }
    }

    private func withdrawAddition() async {
        guard let addition else { return }
        self.addition = nil
        guard addition.isOpenInEngine else { return }
        do {
            try await media.rollBack()
        } catch {
            fail(error)
        }
    }

    // MARK: - The Peer's Videos

    func takeAdded(_ contents: JingleCallDescription, from request: JingleChangeRequest) async {
        guard let agreement else {
            sessions.refuse(request, with: .outOfOrder)
            return
        }
        let names = contents.contents.map(\.name)
        guard let content = contents.contents.first, agreement.names.isDisjoint(with: names),
              !arrivingVideos.contains(where: { names.contains($0.content.name) }) else {
            sessions.refuse(request, with: .malformed)
            return
        }
        // An answer that waits for the engine makes the own video count like any other.
        let answered = addition?.answer == nil ? nil : addition
        // A bundle this session never had cannot be extended.
        let bundle = agreement.remote.bundle == nil ? nil : contents.bundle
        if let bundle, let needed = try? agreement.bundle(adding: content.name) {
            // The peer can count a video in already that waits for the engine here.
            let waiting = arrivingVideos.map(\.content.name) + [answered?.name].compactMap(\.self)
            guard Set(bundle.names).subtracting(waiting) == Set(needed.names).union(names) else {
                sessions.refuse(request, with: .malformed)
                return
            }
        }
        if addition != nil, answered == nil {
            guard role == .responder else {
                sessions.refuse(request, with: .tieBreak)
                return
            }
            await withdrawAddition()
            guard !isClosed else { return }
        }
        sessions.accept(request)
        let kinds = videos.map(\.kind) + arrivingVideos.map(\.content.kind) + [answered?.kind].compactMap(\.self) + contents.contents.map(\.kind)
        guard contents.contents.allSatisfy({ $0.description.media == .video }), kinds.count <= videoLimit, Set(kinds).count == kinds.count else {
            sessions.rejectContents(contents.contents, of: callID, reason: CallEndReason(.unsupportedApplications))
            return
        }
        arrivingVideos += contents.contents.map { ArrivingVideo(content: $0, isBundled: bundle != nil) }
    }

    /// Takes a video the peer added.
    private func join(_ arriving: ArrivingVideo) async {
        guard let agreement else { return }
        let content = arriving.content
        let offered = agreement.fitting(content, isBundled: arriving.isBundled)
        var answer: JingleCallDescription
        do {
            var next = agreement
            try next.add(own: offered, peer: offered, isBundled: arriving.isBundled)
            let offer = try next.remoteOffer()
            try await media.apply(offer: offer.sdp(accepted: next.acceptedBundle))
            guard !isClosed else { return }
            do {
                answer = try await JingleCallDescription(answer: media.makeAnswer(), to: offer)
            } catch {
                guard !isClosed else { return }
                do { try await media.rollBack() } catch { return fail(error) }
                throw error
            }
        } catch {
            guard !isClosed else { return }
            log.debug("The engine refused a video of the peer: \(error), sid: \(callID)")
            sessions.rejectContents([content], of: callID, reason: CallEndReason(.failedApplication))
            return
        }
        guard !isClosed else { return }
        do {
            guard var own = answer.content(named: content.name) else { throw JingleCallError.mismatchedAnswer }
            try self.agreement?.add(own: own, peer: offered.answered(by: own, isBundled: arriving.isBundled), isBundled: arriving.isBundled)
            own.senders = content.senders
            own.categories = content.categories
            let bundle = arriving.isBundled ? try agreement.bundle(adding: content.name) : nil
            answer = try JingleCallDescription(author: role, contents: [own], bundle: bundle)
            var video = CallVideo(content: content, asPeerHasIt: content)
            video.acceptanceID = try sessions.acceptContents(answer, of: callID)
            begin(video)
            await add([JingleTransportUpdate(for: content, candidates: content.transport.candidates)])
        } catch {
            fail(error)
        }
    }

    /// Takes up a video both sides agreed on.
    func begin(_ video: CallVideo) {
        videos.append(video)
        onVideoChange(.agreed)
        awaitPicture(in: video)
    }

    private func awaitPicture(in video: CallVideo) {
        guard video.senders.includes(role.other), !video.isMutedByPeer, !peerPictureNames.contains(video.name) else { return }
        media.awaitPicture(in: video.name)
    }

    /// Takes the first frame of a video after it began or was unmuted.
    func pictureArrived(in contentName: String) {
        guard !isClosed, let video = videos.first(where: { $0.name == contentName }), video.senders.includes(role.other), !video.isMutedByPeer,
              !peerPictureNames.contains(contentName), let picture = media.peerPicture(in: contentName) else { return }
        peerPictureNames.insert(contentName)
        onVideoChange(.peerPicture(video.peerKind, picture))
    }

    private func endPicture(in video: CallVideo) {
        guard peerPictureNames.remove(video.name) != nil else { return }
        onVideoChange(.peerPicture(video.peerKind, nil))
    }

    func changeMute(to isMuted: Bool, of contentName: String?) {
        for index in videos.indices where contentName == nil || contentName == videos[index].name {
            videos[index].isMutedByPeer = isMuted
            if isMuted {
                endPicture(in: videos[index])
            } else {
                awaitPicture(in: videos[index])
            }
        }
    }

    // MARK: - Changes of the Peer

    /// Notes who may send from now on. The engine knows every video as one for both sides, so it hears nothing of this.
    func takeModified(_ senders: [String: JingleContentSenders], from request: JingleChangeRequest) {
        let names = Set(videos.map(\.name) + arrivingVideos.map(\.content.name) + [addition?.name].compactMap(\.self))
        guard names.isSuperset(of: senders.keys) else {
            // Audio always goes both ways.
            sessions.refuse(request, with: agreement?.names.isSuperset(of: senders.keys) == true ? .unsupported : .unknownContent)
            return
        }
        let collides = videos.contains { $0.wideningID != nil && senders[$0.name].map { $0 != .both } == true }
        guard !collides || role == .responder else {
            sessions.refuse(request, with: .tieBreak)
            return
        }
        sessions.accept(request)
        for index in arrivingVideos.indices {
            if let new = senders[arrivingVideos[index].content.name] { arrivingVideos[index].content.senders = new }
        }
        for index in videos.indices {
            guard let new = senders[videos[index].name] else { continue }
            videos[index].senders = new
            if new.includes(role.other) {
                awaitPicture(in: videos[index])
            } else {
                endPicture(in: videos[index])
            }
            if !new.includes(role), isShowing(in: videos[index].name) { refuse(videos[index].kind, .endedByPeer) }
        }
        if let addition, let new = senders[addition.name], !new.includes(role) { refuseAddition(for: addition.kind, .notTaken) }
    }

    func takeRejected(_ names: [String], from request: JingleChangeRequest) async {
        sessions.accept(request)
        await drop(names.filter { name in name == addition?.name || videos.contains { $0.name == name } })
    }

    func takeRemoved(_ names: [String], from request: JingleChangeRequest) async {
        let known = (agreement?.names ?? []).union(arrivingVideos.map(\.content.name) + [addition?.name].compactMap(\.self))
        guard !known.isDisjoint(with: names) else {
            sessions.refuse(request, with: .unknownContent)
            return
        }
        sessions.accept(request)
        await drop(names)
    }

    /// Drops contents the peer turned down or took away.
    private func drop(_ names: [String]) async {
        arrivingVideos.removeAll { names.contains($0.content.name) }
        if let addition, names.contains(addition.name) {
            await withdrawAddition()
            guard !isClosed else { return }
            refuseAddition(for: addition.kind, .notTaken)
        }
        for video in videos where names.contains(video.name) {
            end(video, .endedByPeer)
        }
        guard let agreement else { return }
        for name in agreement.names.intersection(names) {
            guard agreement.local.content(named: name)?.description.media == .video else {
                // Without its audio it is no call any more.
                end(because: CallEndReason(.success))
                return
            }
            try? self.agreement?.remove(name)
        }
    }

    private func end(_ video: CallVideo, _ refusal: CallVideoRefusal) {
        videos.removeAll { $0.name == video.name }
        endPicture(in: video)
        // What belongs in this video is shown there or waits for it to be widened. Either way the peer does not want it.
        refuse(video.kind, refusal)
    }

    // MARK: - Replies

    func settleVideo(_ requestID: String, as outcome: JingleRequestOutcome) async {
        let isAccepted = if case .accepted = outcome { true } else { false }
        if requestID == addition?.requestID {
            // The answer itself can take the peer's user any time.
            guard !isAccepted, let addition, addition.answer == nil else { return }
            await withdrawAddition()
            guard !isClosed else { return }
            refuseAddition(for: addition.kind, .notTaken)
        } else if let index = videos.firstIndex(where: { $0.acceptanceID == requestID }) {
            videos[index].acceptanceID = nil
            guard !isAccepted else { return }
            let video = videos[index]
            sessions.rejectContents([video.content], of: callID, reason: CallEndReason(.failedApplication))
            end(video, .unusable)
            try? agreement?.remove(video.name)
        } else if let index = videos.firstIndex(where: { $0.wideningID == requestID }) {
            videos[index].wideningID = nil
            if isAccepted {
                videos[index].senders = .both
            } else if !videos[index].senders.includes(role) {
                refuse(videos[index].kind, .notBothWays)
            }
        }
    }

    /// Gives up what needs the session, which is gone while the media goes on.
    func sessionLost() {
        enqueue { [self] in
            arrivingVideos = []
            await withdrawAddition()
            for kind in CallVideoKind.allCases where !isClosed && isWanted(kind) && openVideoName(for: kind) == nil {
                refuse(kind, .signallingLost)
            }
        }
    }
}
