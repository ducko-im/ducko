import DuckoTestSupport
import Foundation
import Synchronization
import Testing
import WebRTC
@testable import DuckoCore
@testable import DuckoMedia
@testable import DuckoXMPP

/// Waits for something that takes the engine's threads some time, far longer on a busy Mac than on an idle one.
func soon(
    _ comment: Comment, sourceLocation: SourceLocation = #_sourceLocation, isolation _: isolated (any Actor)? = #isolation, _ condition: () async throws -> Bool
) async throws {
    let end = ContinuousClock.now + .seconds(60)
    while try await !condition() {
        try #require(ContinuousClock.now < end, comment, sourceLocation: sourceLocation)
        try await Task.sleep(for: .milliseconds(10))
    }
}

/// Sends a tone, and notes how loud the other side is.
final class ProgramAudio: SyntheticAudio {
    private let tone = ToneAudio()
    private let heard = Mutex((peak: 0, frames: 0))

    func record(into samples: UnsafeMutableBufferPointer<Int16>, sampleRate: Double) {
        tone.record(into: samples, sampleRate: sampleRate)
    }

    func play(_ samples: UnsafeBufferPointer<Int16>, sampleRate _: Double) {
        let loudest = samples.reduce(0) { max($0, abs(Int($1))) }
        heard.withLock {
            $0.peak = max($0.peak, loudest)
            $0.frames += samples.count
        }
    }

    /// The loudest sample since the last call, once `frames` of them were played.
    func takePeak(of frames: Int = 1) -> Int? {
        heard.withLock { heard in
            guard heard.frames >= frames else { return nil }
            defer { heard = (0, 0) }
            return heard.peak
        }
    }
}

/// One side of a call with the real engine. The other side, where a test has one, is on this Mac as well. A server a test
/// names must be on this Mac too, because the engine contacts it once it has made a description.
final class CallSide: Sendable {
    let audio = ProgramAudio()
    let session: WebRTCCallSession
    private let log = Mutex<[CallMediaEvent]>([])
    private let hasEnded = Atomic(false)

    /// `onEvent` gets every event of the media once it is noted.
    init(unit: UnitScript? = nil, onEvent handle: @escaping @Sendable (CallMediaEvent) async -> Void = { _ in }) throws {
        let audio = audio
        let engine = WebRTCCallEngine(usesHardware: false, configureFactory: Self.keepToThisMac) { onEvent in
            VoiceAudioDevice(
                directory: NoAudioDevices(), limits: .untested, makeUnit: { unit?.makeUnit() ?? SyntheticVoiceUnit(audio: audio) }, onEvent: onEvent
            )
        }
        self.session = try #require(engine.makeSession() as? WebRTCCallSession)
        Task { [self, events = session.events] in
            for await event in events {
                log.withLock { $0.append(event) }
                await handle(event)
            }
            hasEnded.store(true, ordering: .relaxed)
        }
    }

    private static func keepToThisMac(_ factory: RTCPeerConnectionFactory) {
        let options = RTCPeerConnectionFactoryOptions()
        options.ignoreLoopbackNetworkAdapter = false
        options.ignoreEthernetNetworkAdapter = true
        options.ignoreWiFiNetworkAdapter = true
        options.ignoreVPNNetworkAdapter = true
        options.ignoreCellularNetworkAdapter = true
        options.disableNetworkMonitor = true
        factory.setOptions(options)
    }

    var events: [CallMediaEvent] {
        log.withLock { $0 }
    }

    var eventsHaveEnded: Bool {
        hasEnded.load(ordering: .relaxed)
    }

    var candidates: [CallICECandidate] {
        events.compactMap { if case let .candidateFound(candidate) = $0 { candidate } else { nil } }
    }

    var connectionStates: [CallConnectionState] {
        events.compactMap { if case let .connectionChanged(state) = $0 { state } else { nil } }
    }
}

/// A path the media can take, by the credentials of its two ends.
struct MediaPath: Hashable {
    let own: String
    let peer: String

    /// The same path as the other side sees it.
    var reversed: MediaPath {
        MediaPath(own: peer, peer: own)
    }
}

extension WebRTCCallSession {
    /// The paths on which the peer replied to a connectivity check. The media can stay on an older one after a restart of ICE,
    /// for as long as that works.
    func paths() async throws -> Set<MediaPath> {
        let peer = try peer
        return await withCheckedContinuation { continuation in
            peer.statistics { report in
                func credentials(_ candidate: String, of pair: RTCStatistics) -> String? {
                    (pair.values[candidate] as? String).flatMap { report.statistics[$0]?.values["usernameFragment"] as? String }
                }
                let pairs = report.statistics.values.filter { $0.type == "candidate-pair" && ($0.values["responsesReceived"] as? Int ?? 0) > 0 }
                continuation.resume(returning: Set(pairs.compactMap { pair in
                    guard let own = credentials("localCandidateId", of: pair), let peer = credentials("remoteCandidateId", of: pair) else { return nil }
                    return MediaPath(own: own, peer: peer)
                }))
            }
        }
    }

    /// The paths over which this side and `other` reach each other, as this side sees them.
    func paths(sharedWith other: WebRTCCallSession) async throws -> Set<MediaPath> {
        try await paths().intersection(other.paths().map(\.reversed))
    }

    /// The passwords of the servers in use.
    func serverPasswords() throws -> [String?] {
        try peer.configuration.iceServers.map(\.credential)
    }
}

/// A call between two sides in this process. Whatever one tells the other goes through Jingle.
struct LoopbackCall {
    let caller: CallSide
    let callee: CallSide
    /// Without it neither side names a bundle, as with Dino.
    var isBundled = true

    init(calleeUnit: UnitScript? = nil, isBundled: Bool = true) async throws {
        self.caller = try CallSide()
        self.callee = try CallSide(unit: calleeUnit)
        self.isBundled = isBundled
        for side in [caller, callee] {
            try await side.session.useNetwork(CallNetworkAccess(servers: [], allowsDirectConnection: true))
        }
    }

    func close() {
        caller.session.close()
        callee.session.close()
    }

    /// Agrees on the media, or on new credentials, carries the candidates found by then, and waits until both sides reach each
    /// other over the path they lead to. The callee gets `servers` before it answers, if there are any. Returns the path as the caller sees it.
    @discardableResult
    func connect(restartingICE: Bool = false, calleeServers servers: [CallICEServer] = []) async throws -> MediaPath {
        let own = try await JingleCallDescription(offer: caller.session.makeOffer(restartingICE: restartingICE), author: .initiator)
        let offer = try carried(own)
        try await callee.session.apply(offer: offer.sdp(accepted: nil))
        if !servers.isEmpty { try await callee.session.useNetwork(CallNetworkAccess(servers: servers, allowsDirectConnection: true)) }
        let ownAnswer = try await JingleCallDescription(answer: callee.session.makeAnswer(), to: offer)
        let answer = try carried(ownAnswer)
        try await caller.session.apply(answer: answer.sdp(accepted: JingleAcceptedBundle(offered: offer.bundle, answered: answer.bundle)))
        for (side, peer, description) in [(caller, callee, own), (callee, caller, ownAnswer)] {
            try await soon("The engine found no address") { !Self.candidates(of: side, in: description).isEmpty }
            for candidate in Self.candidates(of: side, in: description) {
                try await peer.session.addCandidate(candidate)
            }
        }
        try await soon("The sides did not connect") {
            caller.connectionStates.last == .connected && callee.connectionStates.last == .connected
        }
        // A side that was connected before still is, over the old path.
        let path = try MediaPath(own: own.ownCredentials().ufrag, peer: ownAnswer.ownCredentials().ufrag)
        try await soon("The sides do not reach each other over the new path") {
            try await caller.session.paths(sharedWith: callee.session).contains(path)
        }
        return path
    }

    /// The description as the other side reads it.
    private func carried(_ description: JingleCallDescription) throws -> JingleCallDescription {
        var jingle = XMLElement(name: "jingle", namespace: XMPPNamespaces.jingle)
        for element in try description.elements(under: .all) where isBundled || element.name != "group" {
            jingle.addChild(element)
        }
        return try JingleCallDescription(from: jingle, author: description.author)
    }

    private static func candidates(of side: CallSide, in description: JingleCallDescription) -> [CallICECandidate] {
        side.candidates.flatMap { found -> [CallICECandidate] in
            guard let content = description.contents.first(where: { $0.name == found.contentName }),
                  let candidate = JingleICECandidate(sdp: found.line), candidate.ufrag == content.transport.credentials?.ufrag,
                  let element = JingleTransportUpdate(for: content, candidates: [candidate]).element(under: .all) else { return [] }
            var jingle = XMLElement(name: "jingle", namespace: XMPPNamespaces.jingle)
            jingle.addChild(element)
            let updates = (try? JingleTransportUpdate.updates(in: jingle)) ?? []
            return updates.flatMap { update in update.candidateLines.map { CallICECandidate(contentName: update.name, line: $0) } }
        }
    }

    /// Checks that what one side records from now on arrives at the other, in both directions.
    func expectTone(sourceLocation: SourceLocation = #_sourceLocation) async throws {
        for (name, side) in [("caller", caller), ("callee", callee)] {
            _ = side.audio.takePeak()
            try await soon("The \(name) hears nothing", sourceLocation: sourceLocation) { (side.audio.takePeak() ?? 0) > 2000 }
        }
    }
}

extension VoiceAudioDevice.Limits {
    /// For tests about something else, since a busy Mac can exceed any limit that is short enough to wait for.
    static let untested = VoiceAudioDevice.Limits(start: .seconds(3600), settling: .milliseconds(10), stall: .seconds(3600))
}
