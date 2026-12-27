import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

/// Two people with two devices each call, answer, decline, hang up and lose their connection at random. A seed repeats its
/// run.
@MainActor
struct CallServiceRandomizedTests {
    /// In runs that begin in a call, more happens to the cameras.
    @Test(.timeLimit(.minutes(2)), arguments: [false, true])
    func `whatever happens, one call at most is current, and every device ends up with one fitting row for each call`(beginsInCall: Bool) async throws {
        var seen: Set<CallWorld.Sight> = []
        for seed in 1 ... CallWorld.runs {
            let world = try CallWorld(seed: UInt64(seed), beginsInCall: beginsInCall)
            let problems = await world.run()
            #expect(problems.isEmpty, "Seed \(seed): \(problems.joined(separator: "; "))\n\(world.inputs.joined(separator: "\n"))")
            seen.formUnion(world.seen)
        }
        // Without these, the rules that a run checks would hold for nothing.
        #expect(seen == Set(CallWorld.Sight.allCases))
    }
}

/// A server with two accounts, the network between it and the devices, and the media paths between those.
@MainActor
private final class CallWorld {
    static let runs = ProcessInfo.processInfo.environment["DUCKO_CALL_SEEDS"].flatMap(Int.init) ?? 60
    private static let users = ["alice@example.com", "bob@example.com"]
    private static let end: Duration = .seconds(420)

    /// What the rules are about.
    enum Sight: CaseIterable {
        case liveCall, shownCamera, sharedScreen
    }

    private struct ArchivedStanza {
        let element: DuckoXMPP.XMLElement
        let sentAt: Duration
    }

    private struct Transit {
        let arrival: Duration
        let stanza: DuckoXMPP.XMLElement
        let copy: Copy
    }

    /// How a message reaches a device: as its own, as a copy of one that went to another device, or kept by the server.
    private enum Copy {
        case own
        case sentCarbon
        case receivedCarbon
        case delayed(sentAt: Duration)
    }

    private final class Device {
        let device: CallDevice
        let user: Int
        var isOnline = true
        /// Whether the server still holds the session, so that the device can resume it.
        var hasSession = true
        var hasNetwork = true
        var goesBackAt: (at: Duration, resumes: Bool)?
        var catchUpAt: Duration?
        var inbox: [Transit] = []
        var outbox: [Transit] = []
        var offline: [ArchivedStanza] = []
        var generator: SeededGenerator
        /// The generation of the engine's credentials whose addresses the last change of network took away.
        var lostGeneration = 0
        var isPathUp = false
        /// Whether a call can be open here that only the archive tells the end of, since the user went offline while it rang.
        var awaitsArchive = false
        /// When this device answered or ended which call.
        var decisions: [(callID: String, at: Duration)] = []
        var pathFailsAt: Duration?
        /// The cameras the user turned on for the peer, after seeing their picture.
        var confirmed: Set<ObjectIdentifier> = []
        /// The screens for which the user chose something.
        var chosen: Set<ObjectIdentifier> = []

        init(_ device: CallDevice, user: Int, seed: UInt64) {
            self.device = device
            self.user = user
            self.generator = SeededGenerator(state: seed)
        }

        func latency() -> Duration {
            .milliseconds(Int.random(in: 50 ... 600, using: &generator))
        }
    }

    private let clock = ManualClock(isHeld: true)
    private let start: ContinuousClock.Instant
    private let devices: [Device]
    private let hasArchive: Bool
    private let takesTwoVideos: Bool
    private var archives: [[ArchivedStanza]] = [[], []]
    private var plan: [Input] = []
    private var generator: SeededGenerator
    private(set) var inputs: [String] = []
    private(set) var seen: Set<Sight> = []
    private var problems: [String] = []

    private enum Action {
        case call
        case accept
        case decline
        case hangUp
        case goOffline
        case drop(losesNetwork: Bool, length: Duration, resumes: Bool)
        case openCamera
        case showCamera
        case closeCamera
        case chooseCamera
        case screen(ScreenAction)
    }

    private enum ScreenAction {
        case share, choose, capture, stop, end
    }

    private struct Input {
        let at: Duration
        let action: Action
        let device: Int
    }

    /// An answer or ending that the archive holds.
    private struct Step {
        let kind: String
        let sender: String
        let at: Duration
    }

    init(seed: UInt64, beginsInCall: Bool) throws {
        var generator = SeededGenerator(state: seed &* 7919)
        self.hasArchive = Double.random(in: 0 ..< 1, using: &generator) < 0.7
        self.takesTwoVideos = seed.isMultiple(of: 2)
        self.start = clock.now
        var devices: [Device] = []
        for index in 0 ..< 4 {
            let user = index / 2
            // Ids that need no order between the devices, so that either side can win a tie.
            var ids = SeededGenerator(state: seed &* 31 &+ UInt64(index))
            let callIDs = (0 ..< 32).map { _ in String(ids.next(), radix: 16) }
            let device = try CallDevice(
                "\(Self.users[user])/\(index)-0", contacts: [Self.users[1 - user]], clock: clock, callID: { callIDs[$0 % 32] }
            )
            device.accounts.isDoNotDisturb = Double.random(in: 0 ..< 1, using: &generator) < 0.15
            devices.append(Device(device, user: user, seed: seed &* 104_729 &+ UInt64(index)))
        }
        self.devices = devices
        self.generator = generator
        if beginsInCall {
            self.plan = [Input(at: .milliseconds(100), action: .call, device: 0), Input(at: .milliseconds(3000), action: .accept, device: 2)]
        } else {
            makePlan()
        }
        planCameras(isBusy: beginsInCall)
        plan.sort { $0.at < $1.at }
        for device in devices {
            device.device.onChange = { [weak self, weak device] call, change in
                guard let self, change != .began, change != .merged, change != .becameVideo else { return }
                device?.decisions.append((call.callID, now))
            }
            device.device.onSend = { [weak self, weak device] stanza in
                guard let self, let device else { return }
                if CallXML.breaksVideoRule(stanza) { problems.append("\(device.device.jid) removed or narrowed a video") }
                device.outbox.append(Transit(arrival: later(than: device.outbox.last, by: device.latency()), stanza: stanza, copy: .own))
            }
        }
    }

    /// Inputs bunch up around a few moments, since calls that cross are what the rules are about.
    private func makePlan() {
        for _ in 0 ..< Int.random(in: 3 ... 14, using: &generator) {
            let isAlone = Double.random(in: 0 ..< 1, using: &generator) < 0.6
            let moment = [3000, 5000, 8000, 20000, 62000].randomElement(using: &generator)!
            let at = isAlone ? Int.random(in: 0 ... 150_000, using: &generator) : moment + Int.random(in: 0 ... 1500, using: &generator)
            let action: Action = switch Double.random(in: 0 ..< 16, using: &generator) {
            case ..<4: .call
            case ..<10: .accept
            case ..<11: .decline
            case ..<12.5: .hangUp
            case ..<13: .goOffline
            default: makeDrop()
            }
            plan.append(Input(at: .milliseconds(at), action: action, device: Int.random(in: 0 ..< 4, using: &generator)))
        }
    }

    /// Cameras and screens on both sides go on and off within moments, while a connection or a network comes and goes in between.
    private func planCameras(isBusy: Bool) {
        if isBusy {
            for _ in 0 ..< Int.random(in: 0 ... 3, using: &generator) {
                let at = Duration.milliseconds(Int.random(in: 5000 ... 150_000, using: &generator))
                plan.append(Input(at: at, action: makeDrop(), device: [0, 2].randomElement(using: &generator)!))
            }
        }
        for _ in 0 ..< Int.random(in: 0 ... (isBusy ? 20 : 6), using: &generator) {
            let moment = Int.random(in: 4000 ... 150_000, using: &generator)
            for _ in 0 ..< Int.random(in: 2 ... 16, using: &generator) {
                let action = [
                    Action.openCamera, .openCamera, .showCamera, .showCamera, .closeCamera, .chooseCamera,
                    .screen(.share), .screen(.share), .screen(.choose), .screen(.choose), .screen(.capture), .screen(.capture), .screen(.stop), .screen(.end)
                ].randomElement(using: &generator)!
                let at = moment + Int.random(in: 0 ... 2500, using: &generator)
                let device = isBusy ? [0, 2].randomElement(using: &generator)! : Int.random(in: 0 ..< 4, using: &generator)
                plan.append(Input(at: .milliseconds(at), action: action, device: device))
            }
        }
    }

    private func makeDrop() -> Action {
        let length = [2, 5, 15, 40, 70, 100].randomElement(using: &generator)!
        return .drop(
            losesNetwork: Bool.random(using: &generator), length: .seconds(length),
            resumes: length < 60 && Double.random(in: 0 ..< 1, using: &generator) < 0.7
        )
    }

    private func noteTwoVideos() {
        guard takesTwoVideos else { return }
        for device in devices {
            device.device.accounts.devicesWithTwoVideos = Set(devices.map(\.device.jid))
        }
    }

    private var now: Duration {
        clock.now - start
    }

    /// Stanzas of one connection never overtake each other.
    private func later(than last: Transit?, by latency: Duration) -> Duration {
        max(now + latency, last?.arrival ?? .zero)
    }

    // MARK: - The Run

    func run() async -> [String] {
        noteTwoVideos()
        await settle()
        var steps = 0
        while problems.isEmpty, let next = nextMoment(), next <= Self.end {
            steps += 1
            if steps > 3000 { problems.append("the run does not get on") }
            let isTimerDue = clock.nextDeadline.map { $0 - start <= next } == true
            clock.advance(by: next - now)
            if isTimerDue { await settle() }
            await work()
            check()
        }
        if problems.isEmpty { checkEnd() }
        return Array(Set(problems)).sorted()
    }

    private func nextMoment() -> Duration? {
        var moments = [plan.first?.at, clock.nextDeadline.map { $0 - start }].compactMap(\.self)
        for device in devices {
            moments += [device.goesBackAt?.at, device.catchUpAt, device.pathFailsAt].compactMap(\.self)
            if device.isOnline { moments += [device.inbox.first?.arrival, device.outbox.first?.arrival].compactMap(\.self) }
        }
        return moments.min().map { max($0, now) }
    }

    private func settle() async {
        for device in devices {
            await device.device.settle(isBrief: true)
        }
    }

    private func work() async {
        while let next = plan.first, next.at <= now {
            plan.removeFirst()
            inputs.append("\(next.at) \(devices[next.device].device.jid) \(next.action)")
            await perform(next.action, on: devices[next.device])
            await devices[next.device].device.settle(isBrief: true)
        }
        for device in devices {
            if let back = device.goesBackAt, back.at <= now {
                device.goesBackAt = nil
                await goBack(device, resumes: back.resumes)
            }
            while device.isOnline, let stanza = device.outbox.first, stanza.arrival <= now {
                route(device.outbox.removeFirst().stanza, from: device)
            }
            while device.isOnline, let stanza = device.inbox.first, stanza.arrival <= now {
                deliver(device.inbox.removeFirst(), to: device)
                await device.device.settle(isBrief: true)
            }
            if device.isOnline, let catchUp = device.catchUpAt, catchUp <= now {
                device.catchUpAt = nil
                await finishCatchUp(of: device)
            }
        }
        if movePaths() { await settle() }
    }

    private func perform(_ action: Action, on device: Device) async {
        let service = device.device.service
        switch action {
        case .call:
            // A device that is on a call refuses.
            device.device.press { [id = device.device.accountID] in try await $0.startCall(with: Self.users[1 - device.user], accountID: id) }
        case .accept:
            guard let call = service.current, call.phase == .ringingHere else { return }
            device.device.press { try await $0.accept(call.id) }
        case .decline:
            guard let call = service.current, call.phase == .ringingHere else { return }
            try? service.decline(call.id)
        case .hangUp:
            guard let call = service.current, call.phase != .ringingHere else { return }
            service.hangUp(call.id)
        case .goOffline:
            guard device.isOnline else { return }
            device.awaitsArchive = true
            service.purgeAccount(device.device.accountID)
            await device.device.settle()
            // The goodbyes are on their way before the stream closes.
            for goodbye in device.outbox { route(goodbye.stanza, from: device) }
            device.outbox = []
            await dropConnection(of: device, back: (now + .seconds(30), false))
        case .openCamera:
            service.openCamera()
            await device.device.settle(isBrief: true)
            device.device.engine.cameras.last?.emit(.running)
        case .showCamera:
            if let camera = device.device.engine.cameras.last, !camera.isClosed { device.confirmed.insert(ObjectIdentifier(camera.picture)) }
            service.showCamera()
        case .closeCamera:
            service.closeCamera()
        case .chooseCamera:
            service.chooseCamera(["first", "second", nil].randomElement(using: &generator)!)
        case let .screen(action):
            perform(action, on: device)
        case let .drop(losesNetwork, length, resumes):
            guard device.isOnline else { return }
            if losesNetwork {
                device.hasNetwork = false
                device.lostGeneration = device.device.media?.generation ?? 0
            }
            await dropConnection(of: device, back: (now + length, resumes))
        }
    }

    private func perform(_ action: ScreenAction, on device: Device) {
        let screens = device.device.engine.screens
        switch action {
        case .share:
            try? device.device.service.shareScreen(replacingCamera: Bool.random(using: &generator))
        case .choose:
            // The picker can answer when nobody waits for it any more.
            guard let screen = screens.randomElement(using: &generator), !device.chosen.contains(ObjectIdentifier(screen.picture)) else { return }
            if !screen.isClosed { device.chosen.insert(ObjectIdentifier(screen.picture)) }
            screen.emit(.chosen(.window))
        case .capture:
            guard let screen = screens.randomElement(using: &generator), device.chosen.contains(ObjectIdentifier(screen.picture)) else { return }
            screen.emit(.running)
        case .stop:
            device.device.service.stopSharing()
        case .end:
            screens.last?.emit(.ended([.byUser, .contentGone, .bySystem].randomElement(using: &generator)!))
        }
    }

    private func dropConnection(of device: Device, back: (Duration, Bool)) async {
        device.isOnline = false
        device.catchUpAt = nil
        device.goesBackAt = back
        await device.device.drop()
    }

    // MARK: - The Server

    private func goBack(_ device: Device, resumes: Bool) async {
        device.isOnline = true
        device.hasNetwork = true
        if resumes {
            // The client can read what the server had kept before or after it tells of the resume.
            let readsFirst = Bool.random(using: &device.generator)
            await device.device.resume {
                while readsFirst, let transit = device.inbox.first, transit.arrival <= now {
                    deliver(device.inbox.removeFirst(), to: device)
                    await device.device.settle(isBrief: true)
                }
            }
            return
        }
        // What the server had not delivered is in the archive or kept, and requests bounce. What it never got is lost.
        for transit in device.inbox {
            if transit.stanza.name == "message" {
                keep(transit.stanza, sentAt: transit.arrival, for: device)
            } else {
                bounce(transit.stanza)
            }
        }
        device.inbox = []
        device.outbox = []
        let session = (Int(device.device.jid.resourcePart.split(separator: "-")[1]) ?? 0) + 1
        try? await device.device.beginSession(as: "\(device.device.jid.resourcePart.prefix(1))-\(session)")
        noteTwoVideos()
        for kept in device.offline {
            enqueue(kept.element, as: .delayed(sentAt: kept.sentAt), to: device)
        }
        device.offline = []
        device.catchUpAt = now + .seconds(2)
    }

    private func finishCatchUp(of device: Device) async {
        guard hasArchive else { return await device.device.finishCatchUp(coverage: .noArchive) }
        let archived = archives[device.user].filter { now - $0.sentAt < .seconds(400) }.enumerated().map { index, stanza in
            ArchivedMessage(messageID: "\(index)", forwarded: ForwardedMessage(message: XMPPMessage(element: stanza.element), timestamp: stamp(stanza.sentAt)))
        }
        await device.device.finishCatchUp(with: archived)
        device.awaitsArchive = false
    }

    private func stamp(_ sentAt: Duration) -> String {
        (devices[0].device.date - TimeInterval((now - sentAt).components.seconds)).formatted(.iso8601)
    }

    private func keep(_ stanza: DuckoXMPP.XMLElement, sentAt: Duration, for device: Device) {
        if !hasArchive { device.offline.append(ArchivedStanza(element: stanza, sentAt: sentAt)) }
    }

    private func route(_ stanza: DuckoXMPP.XMLElement, from sender: Device) {
        var stanza = stanza
        stanza.setAttribute("from", value: sender.device.jid.description)
        guard let recipient = stanza.attribute("to").flatMap(JID.parse) else {
            // Only a ping goes to the server.
            enqueue(XMPPIQ(type: .result, id: stanza.attribute("id") ?? "").element, as: .own, to: sender)
            return
        }
        let target = devices.first { recipient == .full($0.device.jid) && $0.hasSession }
        guard stanza.name == "message" else {
            if let target { enqueue(stanza, as: .own, to: target) } else { bounce(stanza) }
            return
        }
        for user in 0 ..< 2 {
            archives[user].append(ArchivedStanza(element: stanza, sentAt: now))
        }
        for device in devices where device !== sender {
            let isOwn = device.user == sender.user
            let copy: Copy = isOwn ? .sentCarbon : target == nil || target === device ? .own : .receivedCarbon
            enqueue(stanza, as: copy, to: device)
        }
    }

    private func bounce(_ stanza: DuckoXMPP.XMLElement) {
        guard stanza.attribute("type") == "set", let sender = devices.first(where: { stanza.attribute("from") == $0.device.jid.description }),
              var error = XMPPIQ.errorReply(for: XMPPIQ(element: stanza), type: .cancel, condition: .serviceUnavailable)?.element else { return }
        error.setAttribute("from", value: stanza.attribute("to") ?? "")
        enqueue(error, as: .own, to: sender)
    }

    private func enqueue(_ stanza: DuckoXMPP.XMLElement, as copy: Copy, to device: Device) {
        device.inbox.append(Transit(arrival: later(than: device.inbox.last, by: device.latency()), stanza: stanza, copy: copy))
    }

    /// Hands `transit` on. The server stamps a message it kept through an outage with when it got it.
    private func deliver(_ transit: Transit, to device: Device) {
        var stanza = transit.stanza
        let sentAt: Duration
        switch transit.copy {
        case .own: sentAt = transit.arrival
        case let .delayed(date): sentAt = date
        case .sentCarbon, .receivedCarbon:
            let isOwn = if case .sentCarbon = transit.copy { true } else { false }
            device.device.receiveCarbon(of: stanza, isOwn: isOwn, sentAt: device.device.date - TimeInterval((now - transit.arrival).components.seconds))
            return
        }
        // Another device's own messages come as carbons only, which are never kept.
        guard stanza.attribute("from")?.hasPrefix(Self.users[device.user]) != true else { return }
        if stanza.name == "message", now - sentAt > .seconds(1) {
            stanza.addChild(DuckoXMPP.XMLElement(name: "delay", namespace: XMPPNamespaces.delay, attributes: ["from": "example.com", "stamp": stamp(sentAt)]))
        }
        device.device.receive(stanza)
    }

    // MARK: - Media Paths

    /// Media flows while both ends agreed on each other's credentials, found after the last change of either's network. Returns
    /// whether any changed.
    private func movePaths() -> Bool {
        var hasMoved = false
        for device in devices {
            guard let call = device.device.current, call.isAnsweredHere, let media = device.device.media else {
                device.isPathUp = false
                device.pathFailsAt = nil
                continue
            }
            let isUp = isPathUp(for: device)
            if isUp != device.isPathUp {
                hasMoved = true
                device.isPathUp = isUp
                device.pathFailsAt = isUp ? nil : now + .seconds(15)
                media.emit(.connectionChanged(isUp ? .connected : .disconnected))
            } else if let failsAt = device.pathFailsAt, failsAt <= now {
                hasMoved = true
                device.pathFailsAt = nil
                media.emit(.connectionChanged(.failed))
            }
        }
        return hasMoved
    }

    private func isPathUp(for device: Device) -> Bool {
        guard let media = device.device.media else { return false }
        return devices.contains { peer in
            guard peer.user != device.user, let other = peer.device.media else { return false }
            return media.isNegotiated(with: other) && other.isNegotiated(with: media)
                && [device, peer].allSatisfy { $0.hasNetwork && $0.device.media.map { media in media.generation }! > $0.lostGeneration }
        }
    }

    // MARK: - Checks

    private func check() {
        for device in devices {
            let calls = device.device.service.calls
            if calls.contains(where: { $0.phase == .live }) { seen.insert(.liveCall) }
            if calls.count(where: \.isCurrent) > 1 { problems.append("\(device.device.jid) has two current calls") }
            for media in device.device.engine.sessions where !media.brokenRules.isEmpty {
                problems.append("\(device.device.jid) misused its engine: \(media.brokenRules)")
            }
            if device.device.engine.sessions.count(where: { !$0.isClosed }) > (device.device.current == nil ? 0 : 1) {
                problems.append("\(device.device.jid) left media open")
            }
            checkCamera(of: device)
            checkScreen(of: device)
        }
    }

    /// The peer sees only a screen the user chose, and none that is closed.
    private func checkScreen(of device: Device) {
        let open = device.device.engine.screens.filter { !$0.isClosed }
        if open.count > (device.device.current?.screen == nil ? 0 : 1) { problems.append("\(device.device.jid) left a screen open") }
        for media in device.device.engine.sessions {
            guard let screen = media.sharedScreen else { continue }
            seen.insert(.sharedScreen)
            if screen.isClosed { problems.append("\(device.device.jid) shows a screen that was withdrawn") }
            if !device.chosen.contains(ObjectIdentifier(screen)) { problems.append("\(device.device.jid) shows a screen nobody chose") }
        }
    }

    /// The camera is on only in the call at hand, and the peer sees only what the user turned on for it.
    private func checkCamera(of device: Device) {
        let open = device.device.engine.cameras.filter { !$0.isClosed }
        if open.count > (device.device.current?.camera == nil ? 0 : 1) { problems.append("\(device.device.jid) left a camera on") }
        for media in device.device.engine.sessions {
            if media.videos.count > (takesTwoVideos ? 2 : 1) { problems.append("\(device.device.jid) has \(media.videos.count) videos") }
            guard let camera = media.shownCamera else { continue }
            seen.insert(.shownCamera)
            if camera.isClosed { problems.append("\(device.device.jid) shows a camera that is off") }
            if !device.confirmed.contains(ObjectIdentifier(camera)) { problems.append("\(device.device.jid) shows a camera nobody turned on") }
        }
    }

    /// In a call that kept its signalling, the peer sees the camera and the screen exactly when they are on.
    private func checkPictures(of device: Device) {
        guard let call = device.device.current, call.phase == .live, !call.isDetached, let media = device.device.media else { return }
        let isOn = call.camera?.isOn == true
        if isOn != (media.shownCamera != nil) { problems.append("\(device.device.jid) has its camera \(isOn ? "on, but shows nothing" : "off, but shows it")") }
        let isSharing = [.waiting, .shown].contains(call.screen?.use)
        if isSharing != (media.sharedScreen != nil) { problems.append("\(device.device.jid) \(isSharing ? "shares, but shows nothing" : "does not share, but shows a screen")") }
        let peers = devices.filter { $0.user != device.user && $0.device.current?.callID == call.callID && $0.device.current?.phase == .live }
        if let peer = peers.first?.device.media, peer.activeVideos != media.activeVideos { problems.append("\(device.device.jid) and its peer have different videos") }
    }

    private func checkEnd() {
        for device in devices {
            checkPictures(of: device)
            for call in device.device.service.calls where call.phase != .live || !isPathUp(for: device) {
                problems.append("\(device.device.jid) left a call in \(call.phase)")
            }
            if !device.outbox.isEmpty { problems.append("\(device.device.jid) did not send everything") }
        }
        let crossed = crossedCalls()
        let hadOutage = inputs.contains { $0.contains("drop") || $0.contains("goOffline") }
        for device in devices {
            let rows = Array(device.device.rows.values)
            let other = devices.first { $0.user == device.user && $0 !== device }!
            for row in rows {
                checkRow(row, of: device, other: other, isCrossed: !row.callIDs.isDisjoint(with: crossed), hadOutage: hadOutage)
            }
            let ids = rows.flatMap(\.callIDs)
            if ids.count != Set(ids).count, !hasCollisions { problems.append("\(device.device.jid) has two rows for a call") }
        }
    }

    private func checkRow(_ row: CallRow, of device: Device, other: Device, isCrossed: Bool, hadOutage: Bool) {
        let name = "\(device.device.jid) \(row.callIDs)"
        let isOpen = device.device.service.calls.contains { !row.callIDs.isDisjoint(with: [$0.callID]) }
        if row.ending == nil, !isOpen, !device.awaitsArchive { problems.append("\(name) never ended") }
        if row.endings > 1 { problems.append("\(name) ended \(row.endings) times") }
        guard !isCrossed, let outcome = row.ending?.outcome else { return }
        let elsewhere = other.device.rows.values.first { !$0.callIDs.isDisjoint(with: row.callIDs) }?.ending?.outcome
        guard hasArchive else { return }
        if outcome == .failed, !hadOutage { problems.append("\(name) failed without an outage") }
        if outcome == .declinedElsewhere, let elsewhere, elsewhere != .declined { problems.append("\(name) declined elsewhere, but \(elsewhere) there") }
        if outcome == .answeredElsewhere, let elsewhere, ![.answered, .failed, .cancelled].contains(elsewhere) {
            problems.append("\(name) answered elsewhere, but \(elsewhere) there")
        }
        guard outcome == .missed || outcome == .missedWhileOnCall else { return }
        if elsewhere == .declined { problems.append("\(name) missed, but declined on the other device") }
        if devices.contains(where: { $0.device.rows.values.contains { $0.isAnsweredHere && !$0.callIDs.isDisjoint(with: row.callIDs) } }) {
            problems.append("\(name) missed, but answered")
        }
    }

    /// The calls about which two devices decided without knowing of each other. They can rightly disagree.
    private func crossedCalls() -> Set<String> {
        var crossed: Set<String> = []
        var steps: [String: [Step]] = [:]
        for stanza in archives[0] {
            guard let message = CallMessage(XMPPMessage(element: stanza.element)) else { continue }
            let kind = CallDevice.summary(of: stanza.element)
            // A call that gave way to a new one of the same person can end as any.
            if kind.contains("expired"), !kind.contains("tie-break") { crossed.insert(message.id) }
            switch message.action {
            case .proceed, .retract, .reject: steps[message.id, default: []].append(Step(kind: kind, sender: stanza.element.attribute("from") ?? "", at: stanza.sentAt))
            case .propose, .ringing, .finish: break
            }
        }
        for (id, steps) in steps {
            let isContested = steps.indices.contains { index in
                steps[(index + 1)...].contains {
                    $0.at - steps[index].at <= .seconds(2) && ($0.kind, $0.sender) != (steps[index].kind, steps[index].sender)
                }
            }
            // What was decided during an outage reaches the others only after it.
            let isLate = devices.contains { device in
                let name = "\(device.device.jid.bareJID)/\(device.device.jid.resourcePart.prefix(1))"
                let sent = steps.filter { $0.sender.hasPrefix(name) }.map(\.at)
                return device.decisions.contains { decision in
                    decision.callID == id && sent.contains { $0 - decision.at > .seconds(2) }
                }
            }
            if isContested || isLate { crossed.insert(id) }
        }
        return crossed
    }

    /// Whether three devices called within moments, or two people had another call running when they called, which can leave
    /// one row more.
    private var hasCollisions: Bool {
        var proposals: [Duration] = []
        var running: Set<String> = []
        for stanza in archives[0] {
            guard let message = CallMessage(XMPPMessage(element: stanza.element)) else { continue }
            switch message.action {
            case .propose:
                if !running.isEmpty { return true }
                proposals.append(stanza.sentAt)
            case .proceed:
                running.insert(message.id)
            case .reject, .retract, .finish:
                running.remove(message.id)
            case .ringing: break
            }
        }
        return proposals.indices.dropLast(2).contains { proposals[$0 + 2] - proposals[$0] <= .milliseconds(1500) }
    }
}
