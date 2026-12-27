import DuckoXMPP
import Foundation

/// The calls of all accounts: who rings, who is answered, and how each call ends. One call at a time rings or runs here.
///
/// Everything that decides about a call runs in one step on the main actor. Work that continues after a suspension finds
/// its call by id again and checks that it still is in the phase the work was meant for.
@MainActor @Observable
public final class CallService {
    // MARK: - Limits

    /// How long a call may wait for its answer, from when it was proposed.
    static let answerLimit: Duration = .seconds(60)
    /// How long after `answerLimit` an answer or ending still on its way counts.
    static let verdictGrace: Duration = .seconds(5)
    /// From when on a rejection without a reason means that nobody answered. Conversations sends one after ringing for 30
    /// seconds, the same as when its user declines.
    static let unansweredRejection: Duration = .seconds(30)
    /// How long an answered call may take until its media flows.
    static let connectLimit: Duration = .seconds(30)
    /// How long the media of a running call may stay away.
    static let reconnectLimit: Duration = .seconds(30)
    /// How long a broken path may come back by itself before Ducko looks for a new one.
    static let recoveryLimit: Duration = .seconds(5)
    /// How long the roster may take to settle, and how long the server may take to name its relays. Both keep the user or
    /// the caller waiting, and a call has 60 seconds in all.
    static let lookupLimit: Duration = .seconds(5)
    /// How many messages about calls, or ids of calls, are kept for later, as others can send any number of them.
    nonisolated static let memoryLimit = 256

    // MARK: - State

    /// Every open call this device knows of, in the order they became known.
    public internal(set) var calls: [Call] = []
    /// What is known of the call that ended last, by its message's id. The message tells it too once it is written, which
    /// takes a moment.
    public internal(set) var lastEnded: (messageID: UUID, record: CallRecord)?
    /// Whom the user is calling while it is still being found out how to reach them, before there is a call.
    var placing: (peer: BareJID, accountID: UUID)?
    /// The media of the current call.
    @ObservationIgnored var line: CallLine?
    /// Told in order about every call that begins, changes or ends. A call that leaves without an outcome, as when the
    /// user goes offline while it rings, reports nothing.
    @ObservationIgnored var onCallChanged: ((Call, CallChange) -> Void)?

    let engine: (any CallMediaEngine)?
    let preferences: CallPreferences
    let clock: CallClock
    @ObservationIgnored private let makeSessions: () -> JingleCallSessions
    @ObservationIgnored private let makeCallID: () -> String
    @ObservationIgnored var accounts: (any CallAccounts)?
    @ObservationIgnored private var sessionsByAccount: [UUID: JingleCallSessions] = [:]
    /// What the account's connection still has to tell before the lack of an answer counts.
    @ObservationIgnored var openQuestions: [UUID: OpenQuestions] = [:]
    @ObservationIgnored private var endedCalls: [CallKey] = []
    /// The answers and endings of calls whose proposal was not read, for when an older page of the archive has it.
    @ObservationIgnored private var strayMessages: [(call: CallKey, arrival: CallArrival)] = []
    @ObservationIgnored private var timers: [UUID: [CallTimer: Task<Void, Never>]] = [:]
    @ObservationIgnored private var pendingTasks: [UUID: Task<Void, Never>] = [:]

    struct CallKey: Hashable {
        let accountID: UUID
        let peer: BareJID
        let callID: String
    }

    enum CallTimer: Hashable {
        case answer
        case verdict
        case connect
        /// Until a broken path counts as lost.
        case reconnect
        /// Until a broken path is replaced.
        case recovery
    }

    init(
        engine: (any CallMediaEngine)?, preferences: CallPreferences, clock: CallClock = CallClock(),
        makeSessions: @escaping () -> JingleCallSessions = { JingleCallSessions() },
        makeCallID: @escaping () -> String = { UUID().uuidString.lowercased() }
    ) {
        self.engine = engine
        self.preferences = preferences
        self.clock = clock
        self.makeSessions = makeSessions
        self.makeCallID = makeCallID
    }

    // MARK: - What Views Ask

    /// The call that rings or runs here.
    public var current: Call? {
        calls.first(where: \.isCurrent)
    }

    public func call(_ id: UUID) -> Call? {
        calls.first { $0.id == id }
    }

    /// The open call that the message `messageID` stands for.
    public func call(messageID: UUID) -> Call? {
        calls.first { $0.messageID == messageID }
    }

    /// The current call when it is with `jidString`.
    public func currentCall(with jidString: String, accountID: UUID) -> Call? {
        current.flatMap { $0.accountID == accountID && $0.peerJIDString == jidString ? $0 : nil }
    }

    /// The call that rings here and waits for the user to accept or decline it.
    public var ringingCall: Call? {
        guard let current, case .ringingHere = current.phase, !current.isAnswering, !isPlacing(to: current.peerJIDString, accountID: current.accountID)
        else { return nil }
        return current
    }

    /// Whether the user is calling `jidString` and there is no call yet, which can take some seconds.
    public func isPlacing(to jidString: String, accountID: UUID) -> Bool {
        placing.map { $0.accountID == accountID && $0.peer.description == jidString } ?? false
    }

    /// Whether the call button of the chat with `jidString` is blocked, since the user is on a call with someone else, or
    /// is calling them or being called by them.
    public func isOnCall(besides jidString: String, accountID: UUID) -> Bool {
        if let current { return current.accountID != accountID || current.peerJIDString != jidString }
        return placing != nil && !isPlacing(to: jidString, accountID: accountID)
    }

    /// Whether the chat with `jidString` offers a call.
    public func canCall(_ jidString: String, accountID: UUID) -> Bool {
        guard engine != nil, let peer = BareJID.parse(jidString) else { return false }
        return accounts?.canBeCalled(peer, accountID: accountID) == true
    }

    /// Asks the contact's online devices that have not told yet whether they take calls.
    public func refreshCallSupport(forJIDString jidString: String, accountID: UUID) async {
        guard engine != nil, let peer = BareJID.parse(jidString) else { return }
        await accounts?.askForCallSupport(of: peer, accountID: accountID)
    }

    /// Whether `call` can be answered now. While Ducko reconnects its caller could not start the session.
    public func canAccept(_ call: Call) -> Bool {
        engine != nil && call.isAnswerable && accounts?.isConnected(call.accountID) == true
    }

    /// The microphone, speaker and camera for the calls from now on, or `nil` for the system's choice.
    public var microphoneID: String? {
        preferences.microphoneID
    }

    public var speakerID: String? {
        preferences.speakerID
    }

    public var cameraID: String? {
        preferences.cameraID
    }

    /// Whether the camera can be turned on in `call` now. The other app may still not take its picture, and one that shows one
    /// video at a time takes none next to the user's screen.
    public func canOpenCamera(in call: Call) -> Bool {
        canAddMedia(to: call) && takesVideo(call) != false && call.screen?.replacesCamera != true
    }

    /// Whether the other app takes video, or `nil` while that is not known, as for anyone outside the contact list.
    public func takesVideo(_ call: Call) -> Bool? {
        guard !call.hasVideo else { return true }
        return call.peerDevice.flatMap { accounts?.takesVideo($0, accountID: call.accountID) }
    }

    /// Whether a camera or a screen can be added to `call` now.
    public func canAddMedia(to call: Call) -> Bool {
        guard case .live = call.phase else { return false }
        return !call.isDetached && accounts?.isConnected(call.accountID) == true
    }

    // MARK: - The Table

    /// The call with `peer` that has `callID`, or lost it in a tie-break.
    func index(ofCall callID: String, with peer: BareJID, accountID: UUID) -> Int? {
        calls.firstIndex { $0.isWith(peer, accountID: accountID) && $0.has(callID: callID) }
    }

    func update(_ id: UUID, _ change: (inout Call) -> Void) {
        guard let index = calls.firstIndex(where: { $0.id == id }) else { return }
        change(&calls[index])
    }

    func begin(_ call: Call) {
        calls.append(call)
        onCallChanged?(call, .began)
    }

    func report(_ change: CallChange, of id: UUID) {
        guard let call = call(id) else { return }
        onCallChanged?(call, change)
    }

    /// Takes the call off the table and frees its media, without a word to anyone. Returns it, or `nil` when it was gone.
    /// With `isOver` false, the archive may begin it again.
    func remove(_ id: UUID, isOver: Bool = true) -> Call? {
        guard let index = calls.firstIndex(where: { $0.id == id }) else { return nil }
        let call = calls.remove(at: index)
        timers.removeValue(forKey: id)?.values.forEach { $0.cancel() }
        closeLine(of: id)
        for callID in isOver ? [call.callID] + call.lostCallIDs : call.lostCallIDs {
            rememberEnded(CallKey(accountID: call.accountID, peer: call.peer, callID: callID))
        }
        return call
    }

    func hasEnded(_ key: CallKey) -> Bool {
        endedCalls.contains(key)
    }

    /// Keeps a late or repeated proposal from beginning a call again.
    func rememberEnded(_ key: CallKey) {
        guard !hasEnded(key) else { return }
        endedCalls.append(key)
        endedCalls.removeFirst(max(0, endedCalls.count - Self.memoryLimit))
    }

    func keepStray(_ arrival: CallArrival, of key: CallKey) {
        strayMessages.append((key, arrival))
        strayMessages.removeFirst(max(0, strayMessages.count - Self.memoryLimit))
    }

    /// Hands over what was kept of the call `key`, whose proposal turned up. With anything kept, the call may begin after all.
    func takeStrays(of key: CallKey) -> [CallArrival] {
        let strays = strayMessages.filter { $0.call == key }.map(\.arrival)
        guard !strays.isEmpty else { return [] }
        strayMessages.removeAll { $0.call == key }
        endedCalls.removeAll { $0 == key }
        return strays
    }

    // MARK: - Signalling

    /// The sessions of the account's calls, which outlive its clients. Nil without an engine, since such a host takes no
    /// part in calls.
    func sessions(for accountID: UUID) -> JingleCallSessions? {
        guard engine != nil else { return nil }
        if let sessions = sessionsByAccount[accountID] { return sessions }
        let sessions = makeSessions()
        sessionsByAccount[accountID] = sessions
        return sessions
    }

    func newCallID() -> String {
        makeCallID()
    }

    // MARK: - Timers and Tasks

    /// Starts `timer` of the call `id` anew, to pass at `deadline`.
    func start(_ timer: CallTimer, of id: UUID, until deadline: ContinuousClock.Instant) {
        timers[id]?[timer]?.cancel()
        timers[id, default: [:]][timer] = Task { [weak self, clock] in
            while clock.now() < deadline {
                guard await (try? clock.sleep(deadline - clock.now())) != nil else { return }
            }
            guard !Task.isCancelled, let self else { return }
            timers[id]?[timer] = nil
            passed(timer, of: id)
        }
    }

    func stop(_ timer: CallTimer, of id: UUID) {
        timers[id]?.removeValue(forKey: timer)?.cancel()
    }

    func isRunning(_ timer: CallTimer, of id: UUID) -> Bool {
        timers[id]?[timer] != nil
    }

    @discardableResult
    func startTask(_ work: @escaping @MainActor (CallService) async -> Void) -> Task<Void, Never> {
        let taskID = UUID()
        let task = Task { [weak self] in
            defer { self?.pendingTasks[taskID] = nil }
            guard let self else { return }
            await work(self)
        }
        pendingTasks[taskID] = task
        return task
    }

    // MARK: - Teardown

    /// Ends the account's calls when the user goes offline, disables or deletes the account, or quits. A call nobody
    /// answered or placed here leaves without an outcome and without a message, so that the user's other devices ring on.
    func purgeAccount(_ accountID: UUID) {
        for call in calls where call.accountID == accountID {
            if call.isWaitingForAnswer || call.isAnsweredHere {
                hangUp(call.id)
            } else {
                leave(call.id)
            }
        }
        openQuestions[accountID] = nil
    }

    /// Drops what is left of a deleted account.
    func forgetAccount(_ accountID: UUID) {
        purgeAccount(accountID)
        sessionsByAccount[accountID] = nil
        endedCalls.removeAll { $0.accountID == accountID }
        strayMessages.removeAll { $0.call.accountID == accountID }
    }

    /// Ends every call, and returns the work still running.
    func takePendingTasks() -> [Task<Void, Never>] {
        for accountID in Set(calls.map(\.accountID)) {
            purgeAccount(accountID)
        }
        let tasks = Array(pendingTasks.values)
        pendingTasks.removeAll()
        return tasks
    }
}
