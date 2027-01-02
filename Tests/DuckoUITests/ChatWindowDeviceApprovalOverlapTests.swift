import DuckoTestSupport
import DuckoXMPP
import Foundation
import Synchronization
import Testing
@testable import DuckoCore
@testable import DuckoUI

/// What a tab holds beside other things that happen at the same time: decisions in other tabs, links, and further actions.
@MainActor
struct ChatWindowDeviceApprovalOverlapTests {
    private typealias Harness = DeviceApprovalHarness

    // MARK: - Several Tabs

    /// Bob's and Carol's chats, both held for the new device 101 of the user's own.
    private func twoHeldTabs() async throws -> DeviceApprovalHarness {
        let harness = try await Harness.open(
            [Harness.bob, Harness.carol], devices: [Harness.bob: [200], Harness.carol: [300], Harness.alice: [101]],
            approved: [Harness.bob: [200], Harness.carol: [300]]
        )
        for jid in [Harness.bob, Harness.carol] {
            try await (harness.tab(jid)).submit("To \(jid)").value
            try #require(harness.tab(jid).deviceApproval?.rows.map(\.device.deviceID) == [101])
        }
        return harness
    }

    @Test func `a decision in one tab's bar also sends what another tab held for the device`() async throws {
        let harness = try await twoHeldTabs()
        let state = try harness.tab()
        try #require(harness.container.selectedState === state)

        try await harness.decide(true, about: 101, of: Harness.alice)

        try await eventually { await Set(harness.sent()) == ["101 200", "101 300"] }
        #expect(await harness.sent().count == 2)
        await harness.close()
    }

    @Test func `no tab sends while a fingerprint sheet is open, and both go by the last decision in it`() async throws {
        let harness = try await twoHeldTabs()
        let state = try harness.tab()
        state.isShowingDeviceFingerprints = true
        #expect(!harness.container.canCycleTabs)
        try await harness.trust(101, of: Harness.alice)
        try await harness.settle()
        #expect(await harness.sent().isEmpty)
        try await harness.refuse(101, of: Harness.alice)

        state.isShowingDeviceFingerprints = false

        try await eventually { await Set(harness.sent()) == ["200", "300"] }
        #expect(await harness.sent().count == 2)
        await harness.close()
    }

    /// The refusal names a device that is decided by the time it arrives.
    @Test func `a decision made while another tab's message is on its way sends that one too`() async throws {
        let harness = try await twoHeldTabs()
        let carol = try harness.tab(Harness.carol)
        await harness.server.transport.blockSends { $0.contains(XMPPNamespaces.omemoBundles) && $0.contains("id=\"101\"") }
        let submission = carol.submit(carol.trimmedDraft)
        await harness.server.transport.waitForBlockedSend()

        try await harness.decide(false, about: 101, of: Harness.alice)
        try await eventually { await harness.sent() == ["200"] }
        #expect(carol.deviceApproval == nil)
        await harness.server.transport.releaseBlockedSends()
        await submission.value

        try await eventually { await harness.sent() == ["200", "300"] }
        await harness.close()
    }

    @Test func `closing a tab drops what it held`() async throws {
        let harness = try await twoHeldTabs()
        let carol = try harness.tab(Harness.carol)
        harness.container.close(ConversationKey(accountID: harness.chat.accountID, jid: Harness.carol))

        try await harness.decide(true, about: 101, of: Harness.alice)

        try await eventually { await harness.sent() == ["101 200"] }
        try await harness.settle()
        #expect(carol.deviceApproval == nil)
        #expect(await harness.sent().count == 1)
        await harness.close()
    }

    /// The moment Carol's tab is closed, after the device was decided about elsewhere.
    enum Closing: CaseIterable {
        case whileItIsSent, whileTheRepeatReadsTheChat
    }

    @Test(arguments: Closing.allCases, [false, true])
    func `a tab that is closed while its message is on its way, or about to be repeated, sends nothing more`(
        _ moment: Closing, closesAll: Bool
    ) async throws {
        let harness = try await twoHeldTabs()
        try harness.tab().endDeviceApproval()
        let carol = try harness.tab(Harness.carol)
        func closeTab() {
            if closesAll {
                harness.container.closeAll()
            } else {
                harness.container.close(ConversationKey(accountID: harness.chat.accountID, jid: Harness.carol))
            }
        }

        switch moment {
        case .whileItIsSent:
            await harness.server.transport.blockSends { $0.contains(XMPPNamespaces.omemoBundles) && $0.contains("id=\"101\"") }
            let submission = carol.submit(carol.trimmedDraft)
            await harness.server.transport.waitForBlockedSend()
            try await harness.refuse(101, of: Harness.alice)
            closeTab()
            await harness.server.transport.releaseBlockedSends()
            await submission.value
        case .whileTheRepeatReadsTheChat:
            let (entered, release) = (AsyncSemaphore(), AsyncSemaphore())
            await harness.chat.store.installFetchConversationsGate(entered: entered, release: release)
            try await harness.refuse(101, of: Harness.alice)
            await entered.wait()
            closeTab()
            await release.signal()
        }

        try await harness.settle()
        #expect(carol.deviceApproval == nil)
        #expect(await harness.sent().isEmpty)
        await harness.close()
    }

    // MARK: - Links

    @Test func `a link's text is not sent by a decision about devices`() async throws {
        let harness = try await Harness.open(devices: [Harness.bob: [200]])
        let state = try harness.tab()
        await state.submit("Hello").value
        state.draftText = ""

        harness.container.openInBackground(Harness.bob, accountID: harness.chat.accountID, draft: RedactedText("From a link"))
        #expect(state.draftText == "From a link")
        #expect(state.deviceApproval == nil)

        try await harness.trust(200, of: Harness.bob)
        try await harness.settle()
        #expect(await harness.sent().isEmpty)
        #expect(state.draftText == "From a link")
        await harness.close()
    }

    /// Each in Carol's chat, whose message waits for a decision about the user's own device 101 again.
    @Test(arguments: [false, true])
    func `a link's text that comes during a send is not held with the message`(decidesInAnotherTab: Bool) async throws {
        let harness = try await twoHeldTabs()
        let carol = try harness.tab(Harness.carol)
        let text = carol.trimmedDraft
        await harness.server.transport.blockSends { $0.contains(XMPPNamespaces.omemoBundles) && $0.contains("id=\"101\"") }
        let submission = carol.submit(text)
        await harness.server.transport.waitForBlockedSend()

        harness.container.openInBackground(Harness.carol, accountID: harness.chat.accountID, draft: RedactedText("From a link"))
        #expect(carol.draftText.isEmpty)
        if decidesInAnotherTab {
            try await harness.decide(false, about: 101, of: Harness.alice)
        }
        await harness.server.transport.releaseBlockedSends()
        await submission.value
        if !decidesInAnotherTab {
            #expect(carol.draftText == text)
            #expect(carol.deviceApproval?.rows.count == 1)
            try await harness.decide(false, about: 101, of: Harness.alice)
        }

        try await eventually { await harness.sent().count == 2 && !carol.isSubmitting }
        #expect(await Set(harness.storedBodies()) == ["To \(Harness.bob)", text])
        #expect(carol.draftText.isEmpty)
        await harness.close()
    }

    @Test(arguments: ["", "Next"])
    func `a link's text that comes during a send fills the field after it, unless the user typed meanwhile`(typed: String) async throws {
        let harness = try await Harness.open(devices: [Harness.bob: [200]], approved: [Harness.bob: [200]])
        let state = try harness.tab()
        await harness.server.transport.blockSends { $0.hasPrefix("<message") }
        let submission = state.submit("Hello")
        await harness.server.transport.waitForBlockedSend()

        harness.container.openInBackground(Harness.bob, accountID: harness.chat.accountID, draft: RedactedText("From a link"))
        state.draftText = typed
        await harness.server.transport.releaseBlockedSends()
        await submission.value

        #expect(state.draftText == (typed.isEmpty ? "From a link" : typed))
        try await harness.settle()
        #expect(await harness.storedBodies() == ["Hello"])
        await harness.close()
    }

    /// A decision made while the files are on their way makes the refusal out of date, so they would go out by themselves.
    @Test(arguments: [false, true])
    func `a link's text that comes while files without a text are refused is not sent with them`(decidesMeanwhile: Bool) async throws {
        try await Harness.withFiles(["a.txt"], devices: [Harness.bob: [200]]) { harness, web, files in
            let state = try harness.tab()
            files.forEach(state.addAttachment)
            await harness.server.transport.blockSends { $0.contains(XMPPNamespaces.omemoBundles) && $0.contains(Harness.bob) }
            let submission = state.submit("")
            await harness.server.transport.waitForBlockedSend()

            harness.container.openInBackground(Harness.bob, accountID: harness.chat.accountID, draft: RedactedText("From a link"))
            if decidesMeanwhile { try await harness.trust(200, of: Harness.bob) }
            await harness.server.transport.releaseBlockedSends()
            await submission.value
            #expect(state.draftText == "From a link")
            if !decidesMeanwhile { try await harness.trust(200, of: Harness.bob) }

            try await harness.settle()
            #expect(await harness.sent().isEmpty)
            #expect(web.requests.isEmpty)
            #expect(state.pendingAttachments.map(\.url) == files)
            #expect(state.draftText == "From a link")
        }
    }

    @Test func `a link's text that comes during a send fills the field while a change is held, and is not sent with that`() async throws {
        let harness = try await Harness.open(devices: [Harness.bob: [200]], approved: [Harness.bob: [200]])
        let state = try harness.tab()
        let message = try await harness.ownMessage()
        await harness.server.transport.blockSends { $0.hasPrefix("<message") }
        let submission = state.submit("Hello")
        await harness.server.transport.waitForBlockedSend()
        harness.container.openInBackground(Harness.bob, accountID: harness.chat.accountID, draft: RedactedText("From a link"))
        try await harness.refuse(200, of: Harness.bob)
        await state.toggleReaction("👍", on: message, acceptsUnencrypted: false)
        let held = try #require(state.deviceApproval?.id)

        await harness.server.transport.releaseBlockedSends()
        await submission.value
        #expect(state.draftText == "From a link")
        #expect(state.deviceApproval?.id == held)
        try await harness.trust(200, of: Harness.bob)

        try await eventually { await harness.sent().count == 2 }
        try await harness.settle()
        #expect(await harness.storedBodies() == ["Hello"])
        #expect(state.draftText == "From a link")
        await harness.close()
    }

    // MARK: - Overlapping Actions

    /// What became of a later reaction by the time the message is refused.
    enum LaterAction: CaseIterable {
        case wentOut, failed, isOnItsWay
    }

    @Test(arguments: LaterAction.allCases)
    func `a message that is refused after a later action started is held, unless that one is`(_ later: LaterAction) async throws {
        let harness = try await Harness.open(devices: [Harness.bob: [200, 201]], approved: [Harness.bob: [200]])
        let state = try harness.tab()
        let message = try await harness.ownMessage()
        await harness.server.transport.blockSends { $0.contains(XMPPNamespaces.omemoBundles) && $0.contains("id=\"201\"") }
        let submission = state.submit("Hello")
        await harness.server.transport.waitForBlockedSend()
        let turn = AsyncSemaphore()
        if later == .isOnItsWay { try harness.queueArrival { await turn.wait() } }
        let reaction = Task { await state.toggleReaction(later == .failed ? "no emoji" : "👍", on: message, acceptsUnencrypted: false) }
        if later == .isOnItsWay {
            try await eventually { state.encryptedActionCount == 2 }
        } else {
            await reaction.value
        }

        await harness.server.transport.releaseBlockedSends()
        await submission.value
        #expect(state.shownDeviceApproval?.rows.map(\.device.deviceID) == [201])
        #expect(state.lastSendError == nil)
        await turn.signal()
        await reaction.value
        try await harness.decide(false, about: 201)

        try await eventually { await harness.storedBodies() == ["Hello"] && !state.isSubmitting }
        #expect(await harness.sent() == Array(repeating: "200", count: later == .failed ? 1 : 2))
        #expect(state.draftText.isEmpty)
        await harness.close()
    }

    @Test func `what an older action holds gives way to a later one that is refused after it`() async throws {
        let harness = try await Harness.open(devices: [Harness.bob: [200]])
        let state = try harness.tab()
        let message = try await harness.ownMessage()
        await harness.server.transport.blockSends { $0.contains(XMPPNamespaces.omemoBundles) && $0.contains(Harness.bob) }
        let submission = state.submit("Hello")
        await harness.server.transport.waitForBlockedSend()
        let turn = AsyncSemaphore()
        try harness.queueArrival { await turn.wait() }
        let reaction = Task { await state.toggleReaction("👍", on: message, acceptsUnencrypted: false) }
        try await eventually { state.encryptedActionCount == 2 }
        await harness.server.transport.releaseBlockedSends()
        await submission.value
        try #require(state.deviceApproval?.sendsMessage == true)

        await turn.signal()
        await reaction.value

        #expect(state.deviceApproval?.sendsMessage == false)
        try await harness.decide(true, about: 200)
        try await eventually { await harness.sent() == ["200"] }
        try await harness.settle()
        #expect(await harness.storedBodies().isEmpty)
        #expect(state.draftText == "Hello")
        await harness.close()
    }

    @Test func `a file that is removed while its refused Retry is about to be held is not asked about`() async throws {
        try await Harness.withFiles(["a.txt"], devices: [Harness.bob: [200]]) { harness, _, files in
            let state = try harness.tab()
            let id = try await harness.failedUpload(of: files[0])
            await harness.server.transport.blockSends { $0.contains(XMPPNamespaces.omemoBundles) && $0.contains(Harness.bob) }
            let retry = Task { await state.retryTransfer(id: id) }
            await harness.server.transport.waitForBlockedSend()
            let (entered, release) = (AsyncSemaphore(), AsyncSemaphore())
            await harness.chat.store.installFetchConversationsGate(entered: entered, release: release)
            await harness.server.transport.releaseBlockedSends()
            await entered.wait()

            state.removeTransfer(id: id)
            await release.signal()
            await retry.value

            #expect(state.sendingTransfers.isEmpty)
            #expect(state.deviceApproval == nil)
        }
    }

    /// The first refusal is only held once the second Retry runs.
    @Test func `a file the user stopped after pressing Retry twice is not uploaded by the last decision`() async throws {
        try await Harness.withFiles(["a.txt"], devices: [Harness.bob: [200]]) { harness, web, files in
            let state = try harness.tab()
            let id = try await harness.failedUpload(of: files[0])
            await harness.server.transport.blockSends { $0.contains(XMPPNamespaces.omemoBundles) && $0.contains(Harness.bob) }
            let first = Task { await state.retryTransfer(id: id) }
            await harness.server.transport.waitForBlockedSend()
            let (entered, release) = (AsyncSemaphore(), AsyncSemaphore())
            await harness.chat.store.installFetchConversationsGate(entered: entered, release: release)
            await harness.server.transport.releaseBlockedSends()
            await entered.wait()
            let (checking, proceed) = (AsyncSemaphore(), AsyncSemaphore())
            await harness.server.store.setBeforeDeviceLoad(of: Harness.bob) {
                await checking.signal()
                await proceed.wait()
            }
            let second = Task { await state.retryTransfer(id: id) }
            await checking.wait()
            await release.signal()
            await first.value
            try #require(state.deviceApproval != nil)

            await state.cancelTransfer(id: id)
            await proceed.signal()
            await second.value
            try #require(state.deviceApproval != nil)
            try await harness.decide(true, about: 200)
            try await eventually { state.deviceApproval == nil }
            try await harness.settle()

            #expect(web.requests.isEmpty)
            #expect(await harness.sent().isEmpty)
            #expect(harness.environment.fileTransferService.wasUploadStopped(id: id))
        }
    }

    /// The user presses Stop while the key of their own new device 101 is still looked up. That lookup then fails, which
    /// leaves Bob's new device 201, whose key is known, to refuse the files.
    private func withStoppedFiles(
        _ names: [String], start: (ChatWindowState, [URL], DeviceApprovalHarness) async throws -> Task<Void, Never>,
        _ body: (DeviceApprovalHarness, ChatWindowState, LoopbackHTTPServer) async throws -> Void
    ) async throws {
        let devices: [String: [UInt32]] = [Harness.bob: [200, 201], Harness.alice: [101]]
        try await Harness.withFiles(names, devices: devices, approved: [Harness.bob: [200]]) { harness, web, files in
            let state = try harness.tab()
            try await harness.server.store.saveTrust(OMEMOTrust(
                accountJID: Harness.alice, peerJID: Harness.bob, deviceID: 201,
                fingerprint: harness.server.fingerprint(of: 201, ownedBy: Harness.bob), trustLevel: .undecided
            ))
            await harness.server.transport.blockSends { $0.contains(XMPPNamespaces.omemoBundles) && $0.contains("id=\"101\"") }
            let action = try await start(state, files, harness)
            await harness.server.transport.waitForBlockedSend()
            try #require(state.sendingTransfers.count == names.count)
            for transfer in state.sendingTransfers {
                await state.cancelTransfer(id: transfer.id)
            }
            await harness.server.transport.releaseBlockedSends()
            await action.value
            try await body(harness, state, web)
        }
    }

    @Test(arguments: [false, true])
    func `a file the user stopped while its devices were looked up is neither asked about nor uploaded`(isRetry: Bool) async throws {
        try await withStoppedFiles(["a.txt"]) { state, files, harness in
            if isRetry {
                let id = try await harness.failedUpload(of: files[0])
                return Task { await state.retryTransfer(id: id) }
            }
            files.forEach(state.addAttachment)
            return state.submit("")
        } _: { harness, state, web in
            #expect(state.deviceApproval == nil)
            #expect(state.lastSendError == nil)
            #expect(state.pendingAttachments.isEmpty)

            try await harness.trust(101, of: Harness.alice)
            try await harness.trust(201, of: Harness.bob)
            try await harness.settle()

            #expect(web.requests.isEmpty)
            #expect(await harness.sent().isEmpty)
            #expect(state.sendingTransfers.count == 1)
        }
    }

    @Test func `a text beside files the user stopped is held and goes out without them`() async throws {
        try await withStoppedFiles(["a.txt", "b.txt"]) { state, files, _ in
            files.forEach(state.addAttachment)
            return state.submit("Hello")
        } _: { harness, state, web in
            #expect(state.draftText == "Hello")
            try await harness.trust(101, of: Harness.alice)
            try await harness.trust(201, of: Harness.bob)

            try await eventually { await harness.sent() == ["101 200 201"] && !state.isSubmitting }
            #expect(await harness.storedBodies() == ["Hello"])
            #expect(web.requests.isEmpty)
        }
    }

    /// The text was not part of what the user sent.
    @Test func `a text typed beside a file the user stopped is not held`() async throws {
        try await withStoppedFiles(["a.txt"]) { state, files, _ in
            files.forEach(state.addAttachment)
            let submission = state.submit("")
            state.draftText = "Not yet"
            return submission
        } _: { harness, state, _ in
            #expect(state.deviceApproval == nil)
            try await harness.trust(101, of: Harness.alice)
            try await harness.trust(201, of: Harness.bob)
            try await harness.settle()
            #expect(await harness.sent().isEmpty)
            #expect(state.draftText == "Not yet")
        }
    }

    /// The contact takes back their request for unencrypted messages meanwhile, so that the retraction is held.
    @Test func `Send Unencrypted ends what is held`() async throws {
        let harness = try await Harness.open(devices: [Harness.bob: [200]])
        let state = try harness.tab()
        let message = try await harness.ownMessage()
        func setRequest(_ request: PlaintextRequest?) async throws {
            try await harness.chat.store.updateConversation(harness.chat.conversationID) { $0.plaintextRequest = request }
        }
        try await setRequest(PlaintextRequest(requester: Harness.bob, reason: nil, isConfirmed: false))
        await state.submit("Hello").value
        try #require(state.offersSendUnencrypted)
        try await setRequest(nil)
        await state.retractMessage(message)
        try #require(state.deviceApproval?.rows.count == 1)

        await state.confirmPlaintextAndSend()
        #expect(state.deviceApproval == nil)
        try await harness.trust(200, of: Harness.bob)

        try await harness.settle()
        #expect(await harness.sent() == ["in the clear"])
        #expect(await harness.storedBodies() == ["Hello"])
        await harness.close()
    }

    enum OlderAction: CaseIterable {
        case message, files, edit, reaction
    }

    /// The older action's refusal comes last, since the answer about Bob's key that it waits for is held back.
    @Test(arguments: OlderAction.allCases)
    func `an older action that is refused last leaves the newer one held and says why it did not go out`(_ older: OlderAction) async throws {
        try await Harness.withFiles(["a.txt"], devices: [Harness.bob: [200]]) { harness, web, files in
            let state = try harness.tab()
            let message = try await harness.ownMessage()
            let isHeldBack = Mutex(false)
            await harness.server.transport.blockSends { stanza in
                guard stanza.contains(XMPPNamespaces.omemoBundles), stanza.contains(Harness.bob) else { return false }
                return isHeldBack.withLock { isHeldBack in
                    defer { isHeldBack = true }
                    return !isHeldBack
                }
            }
            @MainActor func act(_ action: OlderAction) async {
                switch action {
                case .message:
                    await state.submit("Hello").value
                case .files:
                    files.forEach(state.addAttachment)
                    await state.submit("").value
                case .edit:
                    state.startEdit(of: message)
                    state.editText = "Dinner?"
                    await state.saveEdit()
                case .reaction:
                    await state.toggleReaction("👍", on: message, acceptsUnencrypted: false)
                }
            }

            let refused = Task { await act(older) }
            await harness.server.transport.waitForBlockedSend()
            await act(older == .reaction ? .message : .reaction)
            let held = try #require(state.deviceApproval?.id)
            await harness.server.transport.releaseBlockedSends()
            await refused.value

            #expect(state.deviceApproval?.id == held)
            #expect((older == .edit ? state.editError : state.lastSendError) != nil)
            try await harness.decide(true, about: 200)
            try await eventually { await harness.sent() == ["200"] && !state.isSubmitting }
            #expect(await harness.storedBodies() == (older == .reaction ? ["Hello"] : []))
            #expect(state.draftText == (older == .message ? "Hello" : ""))
            #expect(state.pendingAttachments.map(\.url) == (older == .files ? files : []))
            #expect(state.editText == (older == .edit ? "Dinner?" : ""))
            #expect(web.requests.isEmpty)
        }
    }
}
