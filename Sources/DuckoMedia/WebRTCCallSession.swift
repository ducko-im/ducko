import DuckoCore
import Foundation
import os
@preconcurrency import WebRTC

/// One call's connection to the peer. The engine's calls can block while its threads work, so they all happen on a queue of
/// this session's own.
actor WebRTCCallSession: CallMediaSession {
    /// The engine's connection, which keeps its factory and the factory's threads alive.
    private struct Connection {
        let factory: RTCPeerConnectionFactory
        let peer: RTCPeerConnection
        // periphery:ignore - Held because the connection only has a weak reference to it
        let observer: PeerConnectionObserver
    }

    private static let streamID = "call"

    nonisolated let events: AsyncStream<CallMediaEvent>
    nonisolated let audio: VoiceAudioDevice

    private nonisolated let continuation: AsyncStream<CallMediaEvent>.Continuation
    private nonisolated let calls = EngineCalls()
    private let queue = DispatchSerialQueue(label: "im.ducko.media.call", qos: .userInitiated, autoreleaseFrequency: .workItem)
    private let configureFactory: @Sendable (RTCPeerConnectionFactory) -> Void
    /// Made once it is known how the peer may be reached. Until then there is nothing that could look for addresses.
    private var connection: Connection?
    /// Whether the peer made the last offer that both sides agreed on.
    private var hasAnswered = false
    /// Has none for what was never shown.
    private var tracks: [CallVideoKind: RTCVideoTrack] = [:]
    private nonisolated let feeds: [CallVideoKind: VideoFeed] = [.camera: VideoFeed(.camera), .screen: VideoFeed(.screen)]
    /// What the peer sends in each video, by its content.
    private nonisolated let peerPictures = OSAllocatedUnfairLock(uncheckedState: [String: PeerPicture]())

    nonisolated var unownedExecutor: UnownedSerialExecutor {
        queue.asUnownedSerialExecutor()
    }

    init(makeAudioDevice: WebRTCCallEngine.MakeAudioDevice, configureFactory: @escaping @Sendable (RTCPeerConnectionFactory) -> Void) {
        let (events, continuation) = AsyncStream.makeStream(of: CallMediaEvent.self)
        self.events = events
        self.continuation = continuation
        self.configureFactory = configureFactory
        self.audio = makeAudioDevice { continuation.yield($0) }
        audio.prepare()
    }

    // MARK: - Network

    func useNetwork(_ access: CallNetworkAccess) throws {
        guard !calls.isClosed else { throw CallMediaError.closed }
        let configuration = RTCConfiguration(access)
        if let connection {
            guard connection.peer.setConfiguration(configuration) else { throw CallMediaError.refusedServers }
        } else {
            connection = try makeConnection(with: configuration)
        }
    }

    private func makeConnection(with configuration: RTCConfiguration) throws -> Connection {
        let factory = RTCPeerConnectionFactory(audioDevice: audio)
        configureFactory(factory)
        let observer = PeerConnectionObserver { [continuation] in continuation.yield($0) }
        guard let peer = factory.peerConnection(with: configuration, constraints: .none, delegate: observer) else {
            throw CallMediaError.refusedServers
        }
        let microphone = factory.audioTrack(with: factory.audioSource(with: .unprocessedAudio), trackId: "microphone")
        guard peer.add(microphone, streamIds: [Self.streamID]) != nil else { throw CallMediaError.refused(nil) }
        return Connection(factory: factory, peer: peer, observer: observer)
    }

    var peer: RTCPeerConnection {
        get throws {
            guard !calls.isClosed else { throw CallMediaError.closed }
            guard let connection else { throw CallMediaError.noNetwork }
            return connection.peer
        }
    }

    // MARK: - Descriptions

    func makeOffer(restartingICE: Bool) async throws -> String {
        if hasAnswered { try await agreeAnew() }
        return try await Self.withoutCandidates(applyOffer(for: restartingICE ? .iceRestart : .none))
    }

    private func applyOffer(for constraints: RTCMediaConstraints) async throws -> String {
        let peer = try peer
        let offer: String = try await calls.perform { completion in
            peer.offer(for: constraints) { completion(Result($0?.sdp, $1)) }
        }
        try await setLocal(offer, as: .offer)
        return offer
    }

    /// Goes through an exchange of what both sides have already, which the media does not notice and the peer does not see. The
    /// engine keeps notes from the last one that a rollback acts on. After an answer of this side they are wrong, and the
    /// rollback silences the audio. After a rollback itself, the place of a stopped video is not free for the next one.
    private func agreeAnew() async throws {
        let peer = try peer
        guard let own = peer.localDescription?.sdp, let description = peer.remoteDescription?.sdp else { return }
        let peerRole = own.contains("a=setup:active") ? "passive" : "active"
        _ = try await applyOffer(for: .none)
        do {
            try await setRemote(description.replacingOccurrences(of: "a=setup:actpass", with: "a=setup:\(peerRole)"), as: .answer)
        } catch {
            try await setLocal("", as: .rollback)
            throw error
        }
        hasAnswered = false
    }

    func apply(offer: String) async throws {
        try await setRemote(offer, as: .offer)
    }

    func makeAnswer() async throws -> String {
        let peer = try peer
        for transceiver in videoTransceivers {
            var error: NSError?
            transceiver.setDirection(.sendRecv, error: &error)
            if let error { throw CallMediaError.refused(error.localizedDescription) }
        }
        let answer: String = try await calls.perform { completion in
            peer.answer(for: .none) { completion(Result($0?.sdp, $1)) }
        }
        // Once applied, a content without a common codec could not be taken back.
        guard !answer.components(separatedBy: "\r\n").contains(where: { $0.hasPrefix("m=") && $0.split(separator: " ").dropFirst().first == "0" }) else {
            throw CallMediaError.noCommonCodec
        }
        try await setLocal(answer, as: .answer)
        hasAnswered = true
        return Self.withoutCandidates(answer)
    }

    func apply(answer: String) async throws {
        try await setRemote(answer, as: .answer)
        hasAnswered = false
    }

    func rollBack() async throws {
        if try peer.signalingState != .stable { try await setLocal("", as: .rollback) }
        // Otherwise the next offer would carry the video as well.
        let prepared = videoTransceivers.filter(\.mid.isEmpty)
        guard !prepared.isEmpty else { return }
        for transceiver in prepared {
            transceiver.stopInternal()
        }
        try await agreeAnew()
    }

    func addVideo(for kind: CallVideoKind, inPlaceOf unusedName: String?) async throws {
        if hasAnswered { try await agreeAnew() }
        let transceiver = try videoTransceivers.first { $0.mid == unusedName } ?? makeVideo()
        do {
            try transceiver.setCodecPreferences(codecs(for: kind), error: ())
        } catch {
            throw CallMediaError.refused(error.localizedDescription)
        }
    }

    private func makeVideo() throws -> RTCRtpTransceiver {
        let options = RTCRtpTransceiverInit()
        options.direction = .sendRecv
        options.streamIds = [Self.streamID]
        guard let transceiver = try peer.addTransceiver(of: .video, init: options) else { throw CallMediaError.refused(nil) }
        return transceiver
    }

    /// The codecs a video for `kind` offers, the preferred ones first, or `nil` for the engine's own order.
    private func codecs(for kind: CallVideoKind) -> [RTCRtpCodecCapability]? {
        switch kind {
        case .camera: nil
        case .screen: connection.map { VideoCodecs.screenOrder(of: $0.factory.rtpReceiverCapabilities(forKind: kRTCMediaStreamTrackKindVideo).codecs) }
        }
    }

    private var videoTransceivers: [RTCRtpTransceiver] {
        connection?.peer.transceivers.filter { $0.mediaType == .video && !$0.isStopped } ?? []
    }

    func addCandidate(_ candidate: CallICECandidate) async throws {
        let peer = try peer
        // The engine looks at the index only without a name.
        let candidate = RTCIceCandidate(sdp: candidate.line, sdpMLineIndex: 0, sdpMid: candidate.contentName)
        try await calls.perform { completion in
            peer.add(candidate) { completion(Result((), $0)) }
        }
    }

    private func setLocal(_ sdp: String, as type: RTCSdpType) async throws {
        let peer = try peer
        try await calls.perform { completion in
            peer.setLocalDescription(RTCSessionDescription(type: type, sdp: sdp)) { completion(Result((), $0)) }
        }
    }

    private func setRemote(_ sdp: String, as type: RTCSdpType) async throws {
        let peer = try peer
        try await calls.perform { completion in
            peer.setRemoteDescription(RTCSessionDescription(type: type, sdp: sdp)) { completion(Result((), $0)) }
        }
    }

    /// The engine repeats the addresses it found before.
    private static func withoutCandidates(_ sdp: String) -> String {
        sdp.components(separatedBy: "\r\n")
            .filter { !$0.hasPrefix("a=candidate:") && !$0.hasPrefix("a=end-of-candidates") }
            .joined(separator: "\r\n")
    }

    // MARK: - Audio

    nonisolated func setMuted(_ isMuted: Bool) {
        audio.setMuted(isMuted)
    }

    nonisolated func chooseMicrophone(_ id: String?) {
        audio.choose(id, for: .input)
    }

    nonisolated func chooseSpeaker(_ id: String?) {
        audio.choose(id, for: .output)
    }

    // MARK: - Video

    nonisolated func show(_ picture: any CallPicture, as kind: CallVideoKind, in contentName: String) {
        guard let picture = picture as? VideoPicture else { return }
        feeds[kind]?.show(picture, in: contentName)
        Task { await followFeeds() }
    }

    nonisolated func hide(_ kind: CallVideoKind) {
        feeds[kind]?.hide { [weak self] in await self?.followFeeds() }
    }

    /// Gives each video the track of what is shown there, or was last, and takes it from every other.
    private func followFeeds() {
        guard !calls.isClosed, let connection else { return }
        // What is shown goes before the black frames of what was shown there before.
        let feeds = CallVideoKind.allCases.reversed().compactMap { feeds[$0] }.sorted { $0.isShowing && !$1.isShowing }
        for transceiver in videoTransceivers {
            let feed = feeds.first { $0.contentName == transceiver.mid }
            let track = feed.map { track(for: $0, from: connection.factory) }
            guard transceiver.sender.track?.trackId != track?.trackId else { continue }
            if let feed { transceiver.sender.limitBitrate(to: feed.kind.maxBitrate) }
            transceiver.sender.track = track
        }
    }

    private func track(for feed: VideoFeed, from factory: RTCPeerConnectionFactory) -> RTCVideoTrack {
        if let track = tracks[feed.kind] { return track }
        let source: RTCVideoSource
        let track: RTCVideoTrack
        switch feed.kind {
        case .camera:
            source = factory.videoSource()
            track = factory.videoTrack(with: source, trackId: "camera")
        case .screen:
            // The engine keeps the resolution of such a source and lets the frame rate drop when the network gets slow.
            source = factory.videoSource(forScreenCast: true)
            track = factory.videoTrack(with: source, trackId: "screen")
        }
        feed.use(source)
        tracks[feed.kind] = track
        return track
    }

    nonisolated func peerPicture(in contentName: String) -> (any CallPicture)? {
        peerPictures.withLockUnchecked { $0[contentName]?.picture }
    }

    nonisolated func awaitPicture(in contentName: String) {
        Task { await watchPeer(in: contentName) }
    }

    private func watchPeer(in contentName: String) {
        guard !calls.isClosed, let transceiver = videoTransceivers.first(where: { $0.mid == contentName }) else { return }
        if peerPictures.withLockUnchecked({ $0[contentName] }) == nil {
            guard let track = transceiver.receiver.track as? RTCVideoTrack else { return }
            let picture = PeerPicture(track: track) { [continuation] in continuation.yield(.pictureArrived(contentName: contentName)) }
            peerPictures.withLockUnchecked { $0[contentName] = picture }
        }
        peerPictures.withLockUnchecked { $0[contentName] }?.awaitFrame()
    }

    // MARK: - Closing

    nonisolated func close() {
        guard calls.close() else { return }
        feeds.values.forEach { $0.end() }
        audio.end()
        continuation.finish()
        Task { await disconnect() }
    }

    /// Frees the engine's objects on this session's queue, since that waits for the engine's threads.
    private func disconnect() {
        let pictures = peerPictures.withLockUnchecked { pictures in
            defer { pictures = [:] }
            return Array(pictures.values)
        }
        for picture in pictures {
            picture.end()
        }
        connection?.peer.close()
        tracks = [:]
        connection = nil
    }
}

private extension CallVideoKind {
    /// The engine's own limit suits a camera, and leaves the text of a large screen blurred for seconds.
    var maxBitrate: NSNumber? {
        switch self {
        case .camera: nil
        case .screen: 12_000_000
        }
    }
}

private extension RTCRtpSender {
    func limitBitrate(to limit: NSNumber?) {
        let parameters = parameters
        for encoding in parameters.encodings {
            encoding.maxBitrateBps = limit
        }
        self.parameters = parameters
    }
}

private extension RTCConfiguration {
    convenience init(_ access: CallNetworkAccess) {
        self.init()
        iceServers = access.servers.map { RTCIceServer(urlStrings: [$0.url], username: $0.username, credential: $0.password) }
        iceTransportPolicy = access.allowsDirectConnection ? .all : .relay
        sdpSemantics = .unifiedPlan
        // With another policy the engine refuses the answer of a peer that bundles nothing, as Dino.
        bundlePolicy = .balanced
        continualGatheringPolicy = .gatherContinually
        tcpCandidatePolicy = .disabled
    }
}

private extension RTCMediaConstraints {
    static var none: RTCMediaConstraints {
        RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
    }

    static var iceRestart: RTCMediaConstraints {
        RTCMediaConstraints(mandatoryConstraints: [kRTCMediaConstraintsIceRestart: kRTCMediaConstraintsValueTrue], optionalConstraints: nil)
    }

    /// Apple's voice processing already cleaned the sound. The engine cannot know, so its own would run on top.
    static var unprocessedAudio: RTCMediaConstraints {
        let names = ["googEchoCancellation", "googNoiseSuppression", "googAutoGainControl", "googHighpassFilter"]
        return RTCMediaConstraints(
            mandatoryConstraints: Dictionary(uniqueKeysWithValues: names.map { ($0, kRTCMediaConstraintsValueFalse) }), optionalConstraints: nil
        )
    }
}

private extension Result where Failure == any Error {
    /// What a completion handler of the engine was given.
    init(_ value: Success?, _ error: (any Error)?) {
        self = if let value, error == nil { .success(value) } else { .failure(CallMediaError.refused(error?.localizedDescription)) }
    }
}
