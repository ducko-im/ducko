import DuckoTestSupport
import Synchronization
@testable import DuckoCore
@testable import DuckoXMPP

/// The media of a call without any media. It keeps the engine's rules: descriptions in turn, candidates only with the
/// credentials of the peer's description, a DTLS role that never changes, and nothing after `close()`.
final class ScriptedCallMedia: CallMediaSession {
    enum Call: Equatable {
        case addVideo(CallVideoKind)
        case makeOffer(restartingICE: Bool)
        case applyOffer
        case makeAnswer
        case applyAnswer
        case rollBack
    }

    struct RuleBroken: Error {}

    /// A media section of a description this engine makes.
    private struct Section: Equatable {
        let name: String
        let media: JingleMedia
        var direction = "sendrecv"
    }

    private enum Signalling {
        case stable
        case ownOffer([Section], ufrag: String)
        case peerOffer(JingleCallDescription)
    }

    private struct State {
        var signalling = Signalling.stable
        var calls: [Call] = []
        var applied: [String] = []
        var candidates: [String] = []
        /// Counts the credentials the engine made.
        var generation = 0
        var peerUfrags: Set<String> = []
        var peerRole: JingleDTLSSetup?
        /// The credentials both sides use.
        var ownUfrag = ""
        /// What both sides have a description of, in order. None ever goes away.
        var sections: [Section] = []
        var preparedVideos = 0
        var shown: [CallVideoKind: (picture: ScriptedPicture, contentName: String)] = [:]
        var awaited: Set<String> = []
        var pictures: [String: ScriptedPicture] = [:]
        var refusedCall: Call?
        var hold: AsyncSemaphore?
        var isHeld = false
        var isClosed = false
        var networks: [CallNetworkAccess] = []
        var isMuted = false
        var microphone: String?
        var brokenRules: [String] = []
    }

    let events: AsyncStream<CallMediaEvent>
    private let eventContinuation: AsyncStream<CallMediaEvent>.Continuation
    /// Whether it refuses descriptions before it knows which way the peer may be reached.
    private let requiresNetwork: Bool
    /// Begins the credentials this engine makes: `<name>1`, `<name>2` and so on.
    private let name: String
    private let bundles: Bool
    private let state = Mutex(State())

    init(name: String, bundles: Bool = true, requiresNetwork: Bool = false) {
        self.name = name
        self.bundles = bundles
        self.requiresNetwork = requiresNetwork
        (self.events, self.eventContinuation) = AsyncStream.makeStream()
    }

    // MARK: - What a Test Sees and Decides

    var calls: [Call] {
        state.withLock(\.calls)
    }

    /// The peer's descriptions, as the engine got them.
    var applied: [String] {
        state.withLock(\.applied)
    }

    /// The credentials that the peer's candidates belong to, in the order the engine got them.
    var candidates: [String] {
        state.withLock(\.candidates)
    }

    var peerUfrags: Set<String> {
        state.withLock(\.peerUfrags)
    }

    var brokenRules: [String] {
        state.withLock(\.brokenRules)
    }

    var isStable: Bool {
        state.withLock { if case .stable = $0.signalling { true } else { false } }
    }

    /// The videos that both sides can send in.
    var activeVideos: [String] {
        state.withLock { $0.sections.filter { $0.media == .video && $0.direction == "sendrecv" }.map(\.name) }
    }

    /// Every video the engine still has, used or not.
    var videos: [String] {
        state.withLock { $0.sections.filter { $0.media == .video }.map(\.name) }
    }

    /// The camera's picture that goes to the peer.
    var shownCamera: ScriptedPicture? {
        state.withLock { $0.shown[.camera]?.picture }
    }

    /// The screen's picture that goes to the peer.
    var sharedScreen: ScriptedPicture? {
        state.withLock { $0.shown[.screen]?.picture }
    }

    /// The video that carries the screen's picture.
    var screenVideo: String? {
        state.withLock { $0.shown[.screen]?.contentName }
    }

    /// Has the peer send a frame in the video `contentName`.
    func receiveFrame(in contentName: String = "1") {
        let wasAwaited = state.withLock { $0.awaited.remove(contentName) != nil }
        if wasAwaited { eventContinuation.yield(.pictureArrived(contentName: contentName)) }
    }

    var networks: [CallNetworkAccess] {
        state.withLock(\.networks)
    }

    var isMuted: Bool {
        state.withLock(\.isMuted)
    }

    var microphone: String? {
        state.withLock(\.microphone)
    }

    /// Whether a call waits for the semaphore of `holdNextCall()`.
    var isHeld: Bool {
        state.withLock(\.isHeld)
    }

    var isClosed: Bool {
        state.withLock(\.isClosed)
    }

    /// The number of the credentials in use or on offer.
    var generation: Int {
        state.withLock(\.generation)
    }

    /// Whether both descriptions are in place, with `peer`'s present credentials.
    func isNegotiated(with peer: ScriptedCallMedia) -> Bool {
        isStable && !isClosed && peerUfrags == ["\(peer.name)\(peer.generation)"]
    }

    func emit(_ event: CallMediaEvent) {
        eventContinuation.yield(event)
    }

    /// Makes the engine throw the next time it is asked for `call`.
    func refuse(_ call: Call) {
        state.withLock { $0.refusedCall = call }
    }

    /// Makes the next call that concerns a description wait for the returned semaphore, once it is noted in `calls`.
    func holdNextCall() -> AsyncSemaphore {
        let hold = AsyncSemaphore()
        state.withLock { $0.hold = hold }
        return hold
    }

    // MARK: - CallMediaSession

    func useNetwork(_ access: CallNetworkAccess) async throws {
        state.withLock { $0.networks.append(access) }
    }

    func addVideo(for kind: CallVideoKind, inPlaceOf unusedName: String?) async throws {
        try await perform(.addVideo(kind)) { state in
            if let unusedName {
                guard state.sections.contains(where: { $0.name == unusedName && $0.direction == "inactive" }) else { throw RuleBroken() }
            } else {
                state.preparedVideos += 1
            }
        }
    }

    func makeOffer(restartingICE: Bool) async throws -> String {
        try await perform(.makeOffer(restartingICE: restartingICE)) { state in
            guard case .stable = state.signalling, !restartingICE || state.generation > 0 else { throw RuleBroken() }
            var sections = state.sections.isEmpty ? [Section(name: "0", media: .audio)] : state.sections
            for index in sections.indices {
                sections[index].direction = "sendrecv"
            }
            for _ in 0 ..< state.preparedVideos {
                let name = (1...).lazy.map(String.init).first { name in !sections.contains { $0.name == name } }
                sections.append(Section(name: name ?? "", media: .video))
            }
            let ufrag = restartingICE || state.generation == 0 ? self.makeCredentials(in: &state) : state.ownUfrag
            state.signalling = .ownOffer(sections, ufrag: ufrag)
            return self.description(of: sections, ufrag: ufrag, setup: "actpass", hasBundle: self.bundles)
        }
    }

    func apply(offer: String) async throws {
        try await perform(.applyOffer) { state in
            let description = try JingleCallDescription(offer: offer, author: .initiator)
            guard case .stable = state.signalling, Self.areWhole(description, after: state.sections),
                  description.contents.allSatisfy({ $0.transport.setup == .actpass }) else { throw RuleBroken() }
            state.signalling = .peerOffer(description)
            state.applied.append(offer)
        }
    }

    func makeAnswer() async throws -> String {
        try await perform(.makeAnswer) { state in
            guard case let .peerOffer(offer) = state.signalling else { throw RuleBroken() }
            state.signalling = .stable
            let ownRole: JingleDTLSSetup = state.peerRole == .active ? .passive : .active
            state.peerRole = ownRole == .active ? .passive : .active
            let ufrags = Set(offer.contents.compactMap(\.transport.credentials?.ufrag))
            // Without a bundle, an added content brings credentials of its own, which restart nothing.
            if state.generation == 0 || (offer.bundle != nil && ufrags != state.peerUfrags) { state.ownUfrag = self.makeCredentials(in: &state) }
            state.peerUfrags = ufrags
            state.sections = offer.contents.map { content in
                Section(name: content.name, media: content.description.media, direction: content.senders == .none ? "inactive" : "sendrecv")
            }
            return self.description(of: state.sections, ufrag: state.ownUfrag, setup: ownRole.rawValue, hasBundle: offer.bundle != nil)
        }
    }

    func apply(answer: String) async throws {
        try await perform(.applyAnswer) { state in
            let description = try JingleCallDescription(offer: answer, author: .responder)
            let role = description.contents[0].transport.setup
            guard case let .ownOffer(sections, ufrag) = state.signalling, role != .actpass, state.peerRole == nil || state.peerRole == role,
                  Self.areWhole(description, after: sections), description.contents.count == sections.count else { throw RuleBroken() }
            state.signalling = .stable
            state.peerRole = role
            state.applied.append(answer)
            state.peerUfrags = Set(description.contents.compactMap(\.transport.credentials?.ufrag))
            state.ownUfrag = ufrag
            state.preparedVideos = 0
            state.sections = zip(sections, description.contents).map { section, content in
                Section(name: section.name, media: section.media, direction: content.senders == .none ? "inactive" : "sendrecv")
            }
        }
    }

    func rollBack() async throws {
        try await perform(.rollBack) { state in
            state.signalling = .stable
            state.preparedVideos = 0
        }
    }

    /// Whether `description` has every section there was, in its place, and one set of credentials for a bundle.
    private static func areWhole(_ description: JingleCallDescription, after sections: [Section]) -> Bool {
        description.contents.map(\.name).starts(with: sections.map(\.name))
            && (description.bundle == nil || Set(description.contents.map(\.transport.credentials)).count == 1)
    }

    func addCandidate(_ candidate: CallICECandidate) async throws {
        try state.withLock { state in
            let ufrag = JingleICECandidate(sdp: candidate.line)?.ufrag ?? ""
            guard !state.isClosed, state.peerUfrags.contains(ufrag) else {
                state.brokenRules.append("addCandidate \(ufrag)")
                throw RuleBroken()
            }
            state.candidates.append(ufrag)
        }
    }

    func setMuted(_ isMuted: Bool) {
        state.withLock { $0.isMuted = isMuted }
    }

    func chooseMicrophone(_ id: String?) {
        state.withLock { $0.microphone = id }
    }

    func chooseSpeaker(_: String?) {}

    func show(_ picture: any CallPicture, as kind: CallVideoKind, in contentName: String) {
        state.withLock { state in
            guard let picture = picture as? ScriptedPicture, !picture.isClosed, !state.isClosed,
                  !state.shown.contains(where: { $0.key != kind && $0.value.contentName == contentName }),
                  state.sections.contains(Section(name: contentName, media: .video)) else {
                state.brokenRules.append("show \(kind) in \(contentName)")
                return
            }
            state.shown[kind] = (picture, contentName)
        }
    }

    func hide(_ kind: CallVideoKind) {
        state.withLock { $0.shown[kind] = nil }
    }

    func peerPicture(in contentName: String) -> (any CallPicture)? {
        state.withLock { state in
            guard state.sections.contains(Section(name: contentName, media: .video)) else { return nil }
            let picture = state.pictures[contentName] ?? ScriptedPicture()
            state.pictures[contentName] = picture
            return picture
        }
    }

    func awaitPicture(in contentName: String) {
        state.withLock { state in
            if !state.sections.contains(Section(name: contentName, media: .video)) { state.brokenRules.append("awaitPicture in \(contentName)") }
            state.awaited.insert(contentName)
        }
    }

    func close() {
        state.withLock {
            $0.isClosed = true
            $0.shown = [:]
        }
        eventContinuation.finish()
    }

    // MARK: - Rules

    private func perform<T: Sendable>(_ call: Call, _ work: @Sendable (inout State) throws -> T) async throws -> T {
        let hold = state.withLock { state -> AsyncSemaphore? in
            state.calls.append(call)
            if state.isClosed { state.brokenRules.append("\(call) after close") }
            if requiresNetwork, state.networks.isEmpty { state.brokenRules.append("\(call) without a network") }
            defer { state.hold = nil }
            state.isHeld = state.hold != nil
            return state.hold
        }
        await hold?.wait()
        state.withLock { $0.isHeld = false }
        return try state.withLock { state in
            guard !state.isClosed else { throw CancellationError() }
            if state.refusedCall == call {
                state.refusedCall = nil
                throw CancellationError()
            }
            do {
                return try work(&state)
            } catch {
                state.brokenRules.append("\(call)")
                throw error
            }
        }
    }

    private func makeCredentials(in state: inout State) -> String {
        state.generation += 1
        return "\(name)\(state.generation)"
    }

    private func description(of sections: [Section], ufrag: String, setup: String, hasBundle: Bool) -> String {
        let group = hasBundle ? ["a=group:BUNDLE \(sections.map(\.name).joined(separator: " "))"] : []
        let media = sections.flatMap { section in
            [
                "m=\(section.media.rawValue) 9 UDP/TLS/RTP/SAVPF 96", "a=mid:\(section.name)", "a=\(section.direction)",
                "a=ice-ufrag:\(ufrag)", "a=ice-pwd:0123456789abcdefghijkl",
                "a=fingerprint:sha-256 \(Array(repeating: "AB", count: 32).joined(separator: ":"))", "a=setup:\(setup)",
                "a=rtcp-mux", "a=rtpmap:96 \(section.media == .audio ? "opus/48000/2" : "VP8/90000")"
            ]
        }
        return (["v=0", "o=- 0 0 IN IP4 0.0.0.0", "s=-", "t=0 0"] + group + media).map { $0 + "\r\n" }.joined()
    }
}
