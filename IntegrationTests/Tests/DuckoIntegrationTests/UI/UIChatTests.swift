import AppKit
import ApplicationServices
import Carbon.HIToolbox
import DuckoXMPP
import Foundation
import Testing

extension DuckoIntegrationTests.UILayer {
    struct UIChatTests {
        @Test(.enabled(
            if: AppAccessor.appBundleExists && AppAccessor.isAccessibilityTrusted && CLIProcess.binaryExists,
            "Ducko.app missing, AX trust not granted, or DuckoCLI binary missing"
        ))
        @MainActor func `double-clicking a contact opens the chat window`() async throws {
            try await UISeededApp.withSeededApp { app in
                try await Self.openChat(app: app)
            }
        }

        @Test(.enabled(
            if: AppAccessor.appBundleExists && AppAccessor.isAccessibilityTrusted && CLIProcess.binaryExists,
            "Ducko.app missing, AX trust not granted, or DuckoCLI binary missing"
        ))
        @MainActor func `sending a message renders it in the message list`() async throws {
            try await UISeededApp.withSeededApp { app in
                try await Self.openChat(app: app)

                let body = "UI test \(UUID().uuidString)"
                try await app.type(body, intoIdentifier: "message-field")
                try await app.pressReturn(intoIdentifier: "message-field")

                try await app.waitForElement(identifier: "message-list", timeout: TestTimeout.uiElement)
                try await app.waitForDescendant(
                    role: kAXStaticTextRole as String,
                    withSubstring: body,
                    underIdentifier: "message-list"
                )
            }
        }

        @Test(.enabled(
            if: AppAccessor.appBundleExists && AppAccessor.isAccessibilityTrusted && CLIProcess.binaryExists,
            "Ducko.app missing, AX trust not granted, or DuckoCLI binary missing"
        ))
        @MainActor func `incoming messages from a CLI bob appear in the chat window`() async throws {
            let bobProfile = "inttest-ui-bob-\(UUID().uuidString.prefix(8))"
            try await UISeededApp.withSeededApp { app in
                let bob = TestCredentials.bob
                try await Self.openChat(app: app)

                try await CLIProcess.withProcess(profile: bobProfile) { bobCLI in
                    let bobREPL = try await REPLSession.start(cli: bobCLI, credentials: bob)
                    await bobCLI.addCleanup { await bobREPL.terminate() }

                    let body = "ui-recv-\(UUID().uuidString.prefix(8))"
                    try await bobREPL.send("send \(TestCredentials.alice.jid) \(body)")

                    try await app.waitForElement(identifier: "message-list", timeout: TestTimeout.event)
                    try await app.waitForDescendant(
                        role: kAXStaticTextRole as String,
                        withSubstring: body,
                        underIdentifier: "message-list",
                        timeout: TestTimeout.event
                    )
                }
            }
        }

        @MainActor private static func waitUntilTypingInContactSearch(_ app: AppAccessor) async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(1))
            while ContinuousClock.now < deadline {
                if await isTypingInContactSearch(app) { return }
                try await Task.sleep(for: .milliseconds(20))
            }
            let isTyping = await isTypingInContactSearch(app)
            try #require(isTyping, "The contact search field did not keep the keyboard")
        }

        /// Whether the Contacts window is the focused one and its search field has the keyboard.
        @MainActor private static func isTypingInContactSearch(_ app: AppAccessor) async -> Bool {
            let focusedWindow = await app.focusedWindowTitle()
            let hasKeyboard = await app.hasKeyboardFocus(identifier: "contact-search-field")
            return focusedWindow == "Contacts" && hasKeyboard
        }

        @Test(.enabled(
            if: AppAccessor.appBundleExists && AppAccessor.isAccessibilityTrusted && CLIProcess.binaryExists,
            "Ducko.app missing, AX trust not granted, or DuckoCLI binary missing"
        ))
        @MainActor func `a contact's message opens their chat without taking the keyboard`() async throws {
            let bobProfile = "inttest-ui-bob-\(UUID().uuidString.prefix(8))"
            try await UISeededApp.withSeededApp { app in
                let bob = TestCredentials.bob
                try await app.waitForContactRow(bob)

                // The user is typing in the Contacts window, with no chat window open. What is typed so far matches
                // no contact.
                try await app.pressKey(CGKeyCode(kVK_ANSI_F), modifiers: .maskCommand)
                try await app.waitForElement(identifier: "contact-search-field", timeout: TestTimeout.uiElement)
                try await app.replaceText("zz", intoIdentifier: "contact-search-field")
                try await app.waitForAbsence(identifier: "contact-row-\(bob.jid)", timeout: TestTimeout.uiElement)
                let windowsBefore = await app.windowTitles()
                #expect(windowsBefore == ["Contacts"])

                try await CLIProcess.withProcess(profile: bobProfile) { bobCLI in
                    let bobREPL = try await REPLSession.start(cli: bobCLI, credentials: bob)
                    await bobCLI.addCleanup { await bobREPL.terminate() }

                    // The app is the one in front, where a window that opens takes the keyboard unless it is kept
                    // from it. Behind another app it never would, and the checks below would hold for nothing.
                    let isInFront = await app.bringToFront()
                    let isTypingInSearch = await Self.isTypingInContactSearch(app)
                    try #require(isInFront && isTypingInSearch)

                    let body = "ui-quiet-\(UUID().uuidString.prefix(8))"
                    try await bobREPL.send("send \(TestCredentials.alice.jid) \(body)")

                    // The chat window appears on its own. Until the keyboard has been checked, it is only looked
                    // for by reading the window list: resolving an element in it could raise it.
                    try await app.waitForWindowCount(2, timeout: TestTimeout.event)
                    let wasStillInFront = await app.isFrontmost()
                    try #require(wasStillInFront, "Another app came to the front while the chat window opened")
                    // The new window can have the keyboard for a moment before it is put back, so the search field
                    // is given that moment to have it again.
                    try await Self.waitUntilTypingInContactSearch(app)

                    // What is typed next goes on after what was there. Typed over a selection of the whole field, it
                    // would replace it.
                    try await app.typeIntoFocusedElement("bob")
                    try await app.waitForValue("zzbob", identifier: "contact-search-field")

                    // The window is kept back for a second after it opens. Once that is over the keyboard is still
                    // where it was, and the chat counts as opened but not looked at: unread, with nothing telling
                    // the contact it was read.
                    try await Task.sleep(for: .milliseconds(1500))
                    let isTypingInSearchLater = await Self.isTypingInContactSearch(app)
                    #expect(isTypingInSearchLater)
                    try await app.waitForValue("1 unread message", identifier: "chat-tab-\(bob.jid)")
                    let sawReadMarker = await (try? bobREPL.waitForOutput(containing: "read marker", timeout: .seconds(2))) != nil
                    #expect(!sawReadMarker)

                    // A further message, with the chat window already there, leaves the keyboard alone as well.
                    try await bobREPL.send("send \(TestCredentials.alice.jid) \(body)-2")
                    try await app.waitForValue("2 unread messages", identifier: "chat-tab-\(bob.jid)")
                    let isTypingInSearchAfterSecond = await Self.isTypingInContactSearch(app)
                    #expect(isTypingInSearchAfterSecond)

                    // The chat it opened holds the message.
                    try await app.waitForElement(identifier: "message-list", timeout: TestTimeout.event)
                    try await app.waitForDescendant(
                        role: kAXStaticTextRole as String,
                        withSubstring: body,
                        underIdentifier: "message-list",
                        timeout: TestTimeout.event
                    )

                    // The search text hides the contact's row. Once it is cleared, the row shows the same count as the tab.
                    try await app.replaceText("", intoIdentifier: "contact-search-field")
                    try await app.waitForValue("2 unread messages", identifier: "contact-row-\(bob.jid)")

                    // Going to the chat is what makes it read: the count clears and the contact is told. This is
                    // also what shows the check for no read marker above could have failed.
                    try await app.raiseWindow(containing: "message-field")
                    try await app.waitForValue("", identifier: "chat-tab-\(bob.jid)")
                    try await app.waitForValue("", identifier: "contact-row-\(bob.jid)")
                    _ = try await bobREPL.waitForOutput(containing: "read marker", timeout: TestTimeout.event)
                }
            }
        }

        @Test(.enabled(
            if: AppAccessor.appBundleExists && AppAccessor.isAccessibilityTrusted && CLIProcess.binaryExists,
            "Ducko.app missing, AX trust not granted, or DuckoCLI binary missing"
        ))
        @MainActor func `bob composing notification shows as typing on the chat's tab and contact row`() async throws {
            try await UISeededApp.withSeededApp { app in
                let bob = TestCredentials.bob
                let alice = TestCredentials.alice

                try await Self.openChat(app: app)

                let aliceJID = try #require(BareJID.parse(alice.jid))
                let bobJID = try #require(BareJID.parse(bob.jid))
                let bobUsername = try #require(bobJID.localPart)

                var builder = XMPPClientBuilder(
                    domain: bobJID.domainPart,
                    username: bobUsername,
                    password: bob.password
                )
                builder.withPreferredResource("inttest-ui-typing")
                builder.withModule(ChatModule())
                builder.withModule(ChatStatesModule())
                builder.withModule(PresenceModule())
                let client = await builder.build()

                // Register disconnect immediately so a thrown connect()
                // still tears down.
                await app.addCleanup({ await client.disconnect() }, phase: .inApp)

                try await client.connect()
                try await TestHarness.waitForRawEvent(in: client.events, timeout: TestTimeout.connect) { event in
                    if case .connected = event { return true }
                    return false
                }

                // Prime the chat-state context with `.active` before
                // `.composing` per XEP-0085, so a receiver gating on prior
                // negotiation still shows the contact as typing.
                //
                // Address alice's bare JID. Prosody routes to the
                // live resource because the disconnect-side SM
                // `<r/>`/`<a/>` ack handshake prevents earlier tests
                // from leaving stale resources in mod_smacks resumption
                // queue.
                let chatStates = try #require(await client.module(ofType: ChatStatesModule.self))
                let aliceTarget: JID = .bare(aliceJID)
                try await chatStates.sendChatState(.active, to: aliceTarget)
                try await chatStates.sendChatState(.composing, to: aliceTarget)

                try await app.waitForValue("Typing", identifier: "chat-tab-\(bob.jid)", timeout: TestTimeout.event)
                try await app.waitForValue("Typing", identifier: "contact-row-\(bob.jid)", timeout: TestTimeout.event)

                try await chatStates.sendChatState(.active, to: aliceTarget)

                // An empty value is the tab saying nothing: the contact is not typing and nothing is unread.
                try await app.waitForValue("", identifier: "chat-tab-\(bob.jid)", timeout: TestTimeout.event)
                try await app.waitForValue("", identifier: "contact-row-\(bob.jid)", timeout: TestTimeout.event)
            }
        }

        /// Sends `body` from the open chat's composer and returns the identifier of its bubble.
        @MainActor private static func send(_ body: String, app: AppAccessor) async throws -> String {
            try await app.type(body, intoIdentifier: "message-field")
            try await app.pressReturn(intoIdentifier: "message-field")
            try await app.waitForDescendant(role: kAXStaticTextRole as String, withSubstring: body, underIdentifier: "message-list")
            return try #require(await app.lastIdentifier(matchingPrefix: "message-bubble-", underIdentifier: "message-list"))
        }

        /// Opens bob's chat and waits for its composer.
        @MainActor private static func openChat(app: AppAccessor) async throws {
            let bob = TestCredentials.bob
            try await app.waitForContactRow(bob)
            try await app.doubleClick(identifier: "contact-row-\(bob.jid)")
            try await app.waitForElement(identifier: "message-field", timeout: TestTimeout.uiElement)
        }

        /// Opens bob's chat and sends `body` in it, returning the identifier of its bubble.
        @MainActor private static func openChatAndSend(_ body: String, app: AppAccessor) async throws -> String {
            try await openChat(app: app)
            return try await send(body, app: app)
        }

        /// Opens the bubble `identifier` for editing and waits until its editor has the keyboard.
        @MainActor private static func startEditing(_ identifier: String, app: AppAccessor) async throws {
            try await app.rightClick(identifier: identifier)
            try await app.contextMenuItem(title: "Edit")
            try await app.waitForKeyboardFocus(identifier: "message-edit-field")
        }

        @Test(.enabled(
            if: AppAccessor.appBundleExists && AppAccessor.isAccessibilityTrusted && CLIProcess.binaryExists,
            "Ducko.app missing, AX trust not granted, or DuckoCLI binary missing"
        ))
        @MainActor func `correcting a sent message in its bubble leaves the draft, its selection and the reply`() async throws {
            try await UISeededApp.withSeededApp { app in
                let first = "ui-edit-\(UUID().uuidString.prefix(8))"
                let firstBubble = try await Self.openChatAndSend(first, app: app)
                // A reply, so that the message edited carries a quote.
                try await app.rightClick(identifier: firstBubble)
                try await app.contextMenuItem(title: "Reply")
                let reply = "ui-reply-\(UUID().uuidString.prefix(8))"
                let replyBubble = try await Self.send(reply, app: app)

                let draft = "keep this draft"
                try await app.type(draft, intoIdentifier: "message-field")
                try await app.waitForValue(draft, identifier: "message-field")
                try await app.rightClick(identifier: firstBubble)
                try await app.contextMenuItem(title: "Reply")
                try await app.waitForElement(identifier: "reply-compose-bar")
                // Selects "this".
                try await app.setSelectedRange(NSRange(location: 5, length: 4), identifier: "message-field")

                // The editor takes the keyboard without a click, holding the reply's own text without its quote.
                try await Self.startEditing(replyBubble, app: app)
                try await app.waitForValue(reply, identifier: "message-edit-field")
                try await app.typeIntoFocusedElement("!")
                try await app.waitForValue("\(reply)!", identifier: "message-edit-field")
                try await app.pressKey(CGKeyCode(kVK_ANSI_KeypadEnter), modifiers: [])

                try await app.waitForDescendant(role: kAXStaticTextRole as String, withSubstring: "\(reply)!", underIdentifier: replyBubble)
                try await app.waitForDescendant(role: kAXStaticTextRole as String, withSubstring: first, underIdentifier: replyBubble)
                let newest = try await app.lastIdentifier(matchingPrefix: "message-bubble-", underIdentifier: "message-list")
                #expect(newest == replyBubble)
                try await app.waitForValue(draft, identifier: "message-field")
                try await app.waitForElement(identifier: "reply-compose-bar")
                try await app.waitForKeyboardFocus(identifier: "message-field")

                // The draft's selection is where it was before the edit.
                try await app.typeIntoFocusedElement("that")
                try await app.waitForValue("keep that draft", identifier: "message-field")
            }
        }

        @Test(.enabled(
            if: AppAccessor.appBundleExists && AppAccessor.isAccessibilityTrusted && CLIProcess.binaryExists,
            "Ducko.app missing, AX trust not granted, or DuckoCLI binary missing"
        ))
        @MainActor func `the edited bubble's Save button sends the correction`() async throws {
            try await UISeededApp.withSeededApp { app in
                let body = "ui-save-\(UUID().uuidString.prefix(8))"
                let bubble = try await Self.openChatAndSend(body, app: app)

                try await Self.startEditing(bubble, app: app)
                try await app.typeIntoFocusedElement("!")
                try await app.waitForValue("\(body)!", identifier: "message-edit-field")
                try await app.click(identifier: "message-edit-save")

                try await app.waitForAbsence(identifier: "message-edit-field")
                try await app.waitForDescendant(role: kAXStaticTextRole as String, withSubstring: "\(body)!", underIdentifier: bubble)
                try await app.waitForKeyboardFocus(identifier: "message-field")
            }
        }

        @Test(.enabled(
            if: AppAccessor.appBundleExists && AppAccessor.isAccessibilityTrusted && CLIProcess.binaryExists,
            "Ducko.app missing, AX trust not granted, or DuckoCLI binary missing"
        ))
        @MainActor func `Esc closes an edit, keeping the sent text and the draft`() async throws {
            try await UISeededApp.withSeededApp { app in
                let body = "ui-cancel-\(UUID().uuidString.prefix(8))"
                let bubble = try await Self.openChatAndSend(body, app: app)
                let draft = "half written"
                try await app.type(draft, intoIdentifier: "message-field")
                try await app.waitForValue(draft, identifier: "message-field")

                try await Self.startEditing(bubble, app: app)
                try await app.typeIntoFocusedElement(" changed")
                try await app.waitForValue("\(body) changed", identifier: "message-edit-field")
                try await app.pressKey(CGKeyCode(kVK_Escape), modifiers: [])

                try await app.waitForAbsence(identifier: "message-edit-field")
                let shown = try await app.value(identifier: bubble)
                #expect(shown?.contains(body) == true)
                #expect(shown?.contains("changed") == false)
                let newest = try await app.lastIdentifier(matchingPrefix: "message-bubble-", underIdentifier: "message-list")
                #expect(newest == bubble)
                try await app.waitForValue(draft, identifier: "message-field")
            }
        }

        @Test(.enabled(
            if: AppAccessor.appBundleExists && AppAccessor.isAccessibilityTrusted && CLIProcess.binaryExists,
            "Ducko.app missing, AX trust not granted, or DuckoCLI binary missing"
        ))
        @MainActor func `Esc in the composer closes the reply and keeps the draft`() async throws {
            try await UISeededApp.withSeededApp { app in
                let bubble = try await Self.openChatAndSend("ui-reply-\(UUID().uuidString.prefix(8))", app: app)
                try await app.rightClick(identifier: bubble)
                try await app.contextMenuItem(title: "Reply")
                try await app.waitForElement(identifier: "reply-compose-bar")
                let draft = "not sent yet"
                try await app.type(draft, intoIdentifier: "message-field")
                try await app.waitForKeyboardFocus(identifier: "message-field")

                try await app.pressKey(CGKeyCode(kVK_Escape), modifiers: [])

                try await app.waitForAbsence(identifier: "reply-compose-bar")
                try await app.waitForValue(draft, identifier: "message-field")
            }
        }

        @Test(.enabled(
            if: AppAccessor.appBundleExists && AppAccessor.isAccessibilityTrusted && CLIProcess.binaryExists,
            "Ducko.app missing, AX trust not granted, or DuckoCLI binary missing"
        ))
        @MainActor func `pasting a copied image into the composer queues it as an attachment`() async throws {
            try await UISeededApp.withSeededApp { app in
                try await Self.openChat(app: app)
                let image = try #require(NSBitmapImageRep(
                    bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                    isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
                )?.representation(using: .png, properties: [:]))
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setData(image, forType: .png)
                try await app.type("", intoIdentifier: "message-field")
                try await app.waitForKeyboardFocus(identifier: "message-field")

                try await app.pressKey(CGKeyCode(kVK_ANSI_V), modifiers: .maskCommand)

                try await app.waitForElement(identifier: "pending-attachments")
            }
        }
    }
}
