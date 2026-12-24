import Testing
@testable import DuckoCore
@testable import DuckoXMPP

/// The mark once a withholding ended `withholdingEnds` times.
private func mark(_ withholdingEnds: Int = 0) -> PresenceModule.OwnAvatarMark {
    .init(withholdingEnds: withholdingEnds)
}

struct OwnAvatarSessionTests {
    /// A session whose first read ended with `hash`, or failed.
    private static func session(failed: Bool = false, hash: String? = "known") -> OwnAvatarSession {
        var session = OwnAvatarSession()
        _ = session.startFirstRead()
        if failed { session.receiveFailure(since: mark()) } else { _ = session.receiveAnswer(hash: hash) }
        session.endRead()
        return session
    }

    struct Rule: CustomTestStringConvertible {
        let testDescription: String
        let claims: [OwnAvatarSession.Claim]
        var knownHash: String? = "known"
        var isAvatarKnown = true
        var hasFailed = false
        let read: OwnAvatarSession.Read?
    }

    @Test(arguments: [
        Rule(testDescription: "the known hash", claims: [.hash("known"), .metadata("known")], read: nil),
        Rule(testDescription: "the known hash after a failed read", claims: [.hash("known")], hasFailed: true, read: .plain),
        Rule(testDescription: "the known hash while the own avatar is unknown", claims: [.hash("known")], isAvatarKnown: false, read: .plain),
        Rule(testDescription: "another hash", claims: [.hash("other")], read: .resetting),
        Rule(testDescription: "another hash while the own avatar is unknown", claims: [.hash("other")], isAvatarKnown: false, read: .plain),
        Rule(testDescription: "an empty photo", claims: [.hash(nil)], read: .resetting),
        Rule(testDescription: "an empty photo while there is no picture", claims: [.hash(nil)], knownHash: nil, read: .plain),
        Rule(testDescription: "other metadata", claims: [.metadata("other")], read: .plain),
        Rule(testDescription: "empty metadata while there is no picture", claims: [.metadata(nil)], knownHash: nil, read: nil),
        Rule(testDescription: "several claims, one of which needs a reset", claims: [.hash("known"), .metadata("other"), .hash("other")], read: .resetting)
    ])
    func `Claims lead to the read they need`(rule: Rule) {
        var session = Self.session(failed: rule.hasFailed, hash: rule.knownHash)
        for claim in rule.claims {
            session.collect(claim)
        }

        let read = session.startReadForClaims(isAvatarKnown: rule.isAvatarKnown, knownHash: rule.knownHash, mark: mark())

        #expect(read == rule.read)
    }

    @Test
    func `A hash already reset for is read again without a reset`() {
        var session = Self.session()
        session.collect(.hash("other"))
        let first = session.startReadForClaims(isAvatarKnown: true, knownHash: "known", mark: mark())
        _ = session.receiveAnswer(hash: "known")
        session.endRead()

        session.collect(.hash("other"))
        let second = session.startReadForClaims(isAvatarKnown: true, knownHash: "known", mark: mark())

        #expect([first, second] == [.resetting, .plain])
    }

    @Test(arguments: [nil, "known"])
    func `An empty photo during a read needs no other one when that read found no picture`(answer: String?) {
        var session = OwnAvatarSession()
        _ = session.startFirstRead()
        session.collect(.hash(nil))
        _ = session.receiveAnswer(hash: answer)
        session.endRead()

        let read = session.startReadForClaims(isAvatarKnown: true, knownHash: answer, mark: mark())

        #expect((read == nil) == (answer == nil))
    }

    @Test
    func `A failed read is tried again on its own once for each withholding that ended since it began`() {
        var session = Self.session(failed: true)
        let unchanged = session.startReadForClaims(isAvatarKnown: false, knownHash: "known", mark: mark())
        let first = session.startReadForClaims(isAvatarKnown: false, knownHash: "known", mark: mark(1))
        session.receiveFailure(since: mark(1))
        session.endRead()
        let second = session.startReadForClaims(isAvatarKnown: false, knownHash: "known", mark: mark(1))

        #expect(unchanged == nil)
        #expect(first == .plain)
        #expect(second == nil)
    }

    @Test
    func `Claims wait while a publication runs`() {
        var session = Self.session()
        session.beginPublication()
        session.collect(.hash("other"))
        let during = session.startReadForClaims(isAvatarKnown: true, knownHash: "known", mark: mark())
        session.endPublication()
        let after = session.startReadForClaims(isAvatarKnown: true, knownHash: "known", mark: mark())

        #expect(during == nil)
        #expect(after == .resetting)
    }

    @Test
    func `A presence starts a read only while one is owed`() {
        var settled = Self.session()
        let whileKnown = settled.startReadForPresence(isAvatarKnown: true)
        let whileUnknown = settled.startReadForPresence(isAvatarKnown: false)
        let whileReading = settled.startReadForPresence(isAvatarKnown: false)
        var failed = Self.session(failed: true)
        let afterFailure = failed.startReadForPresence(isAvatarKnown: true)
        var published = Self.session(failed: true)
        published.publicationTookEffect()
        let afterPublication = published.startReadForPresence(isAvatarKnown: true)

        #expect(!whileKnown)
        #expect(whileUnknown)
        #expect(!whileReading)
        #expect(afterFailure)
        #expect(!afterPublication)
    }

    /// Whatever the order, the session has nothing left to decide once what runs has ended, and knows the server's
    /// picture.
    @Test(arguments: 0 ..< 200 as Range<UInt64>)
    func `Any order of claims, reads and publications ends with nothing left to read`(seed: UInt64) {
        var generator = SeededGenerator(state: seed)
        var play = SessionPlay()
        for step in 1 ... 40 {
            play.takeRandomStep(step, using: &generator)
        }
        play.endPublication(tookEffect: false)
        play.collect(.hash(play.serverHash))
        for _ in 0 ..< 5 {
            play.endRead(fails: false)
        }

        #expect(!play.isReading)
        #expect(play.isAvatarKnown && play.knownHash == play.serverHash)
        let left = play.session.startReadForClaims(isAvatarKnown: play.isAvatarKnown, knownHash: play.knownHash, mark: play.mark)
        #expect(left == nil)
        #expect(!play.wasLeftUnknown)
    }
}

/// A session played against a server whose picture changes, with the own avatar as the presence module would know it.
private struct SessionPlay {
    var session: OwnAvatarSession
    private(set) var serverHash: String? = "h0"
    private(set) var isAvatarKnown = false
    private(set) var knownHash: String?
    private(set) var isReading = false
    /// What the running read will answer: the picture as the server held it when it was asked.
    private var answer: String?
    private var isPublishing = false
    private(set) var mark = PresenceModule.OwnAvatarMark(withholdingEnds: 0)
    private var readMark = PresenceModule.OwnAvatarMark(withholdingEnds: 0)
    private var publicationMark = PresenceModule.OwnAvatarMark(withholdingEnds: 0)
    /// The mark the last read began with when it failed.
    private var failedMark: PresenceModule.OwnAvatarMark?
    /// Whether the session ever came to rest without knowing the picture, although the last read did not fail or a
    /// withholding ended since it began.
    private(set) var wasLeftUnknown = false

    init() {
        self.session = OwnAvatarSession()
        if session.startFirstRead() { start(.plain) }
    }

    mutating func takeRandomStep(_ step: Int, using generator: inout SeededGenerator) {
        switch Int.random(in: 0 ..< 7, using: &generator) {
        case 0:
            serverHash = Bool.random(using: &generator) ? nil : "h\(step)"
            collect(.hash(serverHash))
        case 1:
            collect(.hash("stale"))
        case 2:
            collect(.metadata(serverHash))
        case 3:
            endRead(fails: Bool.random(using: &generator))
        case 4 where !isPublishing:
            isPublishing = true
            publicationMark = mark
            session.beginPublication()
        case 5:
            endWithholding(settingHash: "w\(step)")
        default:
            endPublication(tookEffect: Bool.random(using: &generator))
        }
    }

    mutating func collect(_ claim: OwnAvatarSession.Claim) {
        session.collect(claim)
        decide()
    }

    /// The last resource without avatar support sets a picture and leaves.
    private mutating func endWithholding(settingHash hash: String) {
        serverHash = hash
        mark = .init(withholdingEnds: mark.withholdingEnds + 1)
        isAvatarKnown = false
        if session.startReadForPresence(isAvatarKnown: false) { start(.plain) }
    }

    mutating func endRead(fails: Bool) {
        guard isReading else { return }
        isReading = false
        if fails {
            session.receiveFailure(since: readMark)
            failedMark = readMark
        } else if session.receiveAnswer(hash: answer) {
            failedMark = nil
            isAvatarKnown = readMark == mark
            if isAvatarKnown { knownHash = answer }
        }
        session.endRead()
        decide()
    }

    mutating func endPublication(tookEffect: Bool) {
        guard isPublishing else { return }
        isPublishing = false
        if tookEffect {
            serverHash = "published"
            isAvatarKnown = publicationMark == mark
            knownHash = serverHash
            failedMark = nil
            session.publicationTookEffect()
        }
        session.endPublication()
        decide()
    }

    private mutating func decide() {
        start(session.startReadForClaims(isAvatarKnown: isAvatarKnown, knownHash: knownHash, mark: mark))
        if !isReading, !isPublishing, !isAvatarKnown, failedMark != mark { wasLeftUnknown = true }
    }

    private mutating func start(_ read: OwnAvatarSession.Read?) {
        guard let read else { return }
        if read == .resetting { isAvatarKnown = false }
        isReading = true
        readMark = mark
        answer = serverHash
    }
}

/// SplitMix64, so a failing order can be played again from its seed.
private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }
}
