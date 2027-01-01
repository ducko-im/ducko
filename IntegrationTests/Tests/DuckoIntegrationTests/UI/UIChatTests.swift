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
        @MainActor func `clicking a contact link in a message fills in Add Contact`() async throws {
            try await UISeededApp.withSeededApp { app in
                try await Self.openChat(app: app)
                let address = "link-\(UUID().uuidString.prefix(8).lowercased())@example.com"

                // Long enough to fill several lines, so the middle of the bubble is on the link.
                try await app.type("xmpp:\(address)?roster;name=\(String(repeating: "Link", count: 60))", intoIdentifier: "message-field")
                try await app.pressReturn(intoIdentifier: "message-field")
                try await app.pollUntil(timeout: TestTimeout.uiElement) {
                    try await app.containsDescendant(role: "AXLink", withSubstring: address, underIdentifier: "message-list")
                }
                let bubble = try #require(await app.lastIdentifier(matchingPrefix: "message-bubble-", underIdentifier: "message-list"))
                try await app.clickWithMouse(identifier: bubble)

                try await app.waitForElement(identifier: "add-contact-window")
                try await app.waitForValue(address, identifier: "add-contact-jid-field")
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

        @Test(.enabled(
            if: AppAccessor.appBundleExists && AppAccessor.isAccessibilityTrusted && CLIProcess.binaryExists,
            "Ducko.app missing, AX trust not granted, or DuckoCLI binary missing"
        ))
        @MainActor func `reacting from a message's menu shows a chip there, beside the contact's own`() async throws {
            let bobProfile = "inttest-ui-bob-\(UUID().uuidString.prefix(8))"
            try await UISeededApp.withSeededApp { app in
                let alice = TestCredentials.alice
                try await Self.openChat(app: app)
                let bobName = try #require(await app.label(identifier: "chat-header-title"))

                try await CLIProcess.withProcess(profile: bobProfile) { bobCLI in
                    let bobREPL = try await REPLSession.start(
                        cli: bobCLI, credentials: TestCredentials.bob, arguments: ["--output", "plain"]
                    )
                    await bobCLI.addCleanup { await bobREPL.terminate() }
                    let body = "ui-react-\(UUID().uuidString.prefix(8))"
                    let bubble = try await Self.send(body, app: app)
                    _ = try await bobREPL.waitForOutput(containing: body, timeout: TestTimeout.event)

                    try await app.rightClick(identifier: bubble)
                    try await app.contextMenuItem(title: "React…")
                    try await app.waitForElement(identifier: "reaction-pick-👍")
                    try await app.click(identifier: "reaction-pick-👍")

                    try await Self.waitForReactions(["👍"], on: bubble, app: app)
                    try await app.waitForDescendantButton(label: "👍, You", underIdentifier: bubble)
                    _ = try await bobREPL.waitForOutput(containing: "reaction by \(alice.jid)", timeout: TestTimeout.event)

                    try await bobREPL.send("/react \(alice.jid) ❤️")
                    try await Self.waitForReactions(["👍", "❤️"], on: bubble, app: app)
                    try await app.waitForDescendantButton(label: "❤️, \(bobName)", underIdentifier: bubble)

                    // A press on the user's own chip takes the reaction back.
                    try await app.clickDescendantButton(label: "👍, You", underIdentifier: bubble)
                    try await Self.waitForReactions(["❤️"], on: bubble, app: app)
                    _ = try await bobREPL.waitForOutput(containing: "reactions removed by \(alice.jid)", timeout: TestTimeout.event)
                }
            }
        }

        /// Waits until the bubble `identifier` shows a chip for each of `emojis`, in that order, and no other.
        @MainActor private static func waitForReactions(_ emojis: [String], on identifier: String, app: AppAccessor) async throws {
            try await app.waitForOrderedIdentifiers(
                emojis.map { "message-reaction-\($0)" }, matchingPrefixes: ["message-reaction-"], in: identifier, timeout: TestTimeout.event
            )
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

        /// Opens a tab for bob and then one for carol, which leaves carol's selected. Returns their identifiers.
        @MainActor private static func openTwoTabs(app: AppAccessor) async throws -> (bob: String, carol: String) {
            try await openChat(app: app)
            let bobTab = "chat-tab-\(TestCredentials.bob.jid)"
            let carolTab = "chat-tab-\(TestCredentials.carol.jid)"
            try await app.waitForElement(identifier: bobTab)
            try await app.doubleClick(identifier: "contact-row-\(TestCredentials.carol.jid)")
            try await waitForTabs([bobTab, carolTab], app: app)
            let carolName = try #require(await app.label(identifier: carolTab))
            try await app.waitForLabel(carolName, identifier: "chat-header-title")
            return (bobTab, carolTab)
        }

        /// Waits until the chat window's bar holds `tabs` in that order. Other tabs in it are ignored.
        @MainActor private static func waitForTabs(_ tabs: [String], app: AppAccessor) async throws {
            try await app.waitForOrderedIdentifiers(tabs, matchingPrefixes: tabs, in: "chat-tab-bar")
        }

        @Test(.enabled(
            if: AppAccessor.appBundleExists && AppAccessor.isAccessibilityTrusted && CLIProcess.binaryExists,
            "Ducko.app missing, AX trust not granted, or DuckoCLI binary missing"
        ))
        @MainActor func `dragging a tab keeps the selected chat, and the menu command moves the selected tab back`() async throws {
            try await UISeededApp.withSeededApp { app in
                let (bobTab, carolTab) = try await Self.openTwoTabs(app: app)
                let selectedTitle = try await app.label(identifier: "chat-header-title")

                let slip = try await app.dragTab(bobTab, past: carolTab)

                #expect(slip <= 1)
                try await Self.waitForTabs([carolTab, bobTab], app: app)
                let titleAfterDrag = try await app.label(identifier: "chat-header-title")
                #expect(titleAfterDrag == selectedTitle)

                try await app.clickMenuItem(title: "Move Tab Right")

                try await Self.waitForTabs([bobTab, carolTab], app: app)
            }
        }

        @Test(.enabled(
            if: AppAccessor.appBundleExists && AppAccessor.isAccessibilityTrusted && CLIProcess.binaryExists,
            "Ducko.app missing, AX trust not granted, or DuckoCLI binary missing"
        ))
        @MainActor func `a tab's menu moves the tab and closes it`() async throws {
            try await UISeededApp.withSeededApp { app in
                let (bobTab, carolTab) = try await Self.openTwoTabs(app: app)

                try await app.rightClick(identifier: bobTab)
                try await app.contextMenuItem(title: "Move Tab Right")
                try await Self.waitForTabs([carolTab, bobTab], app: app)

                try await app.rightClick(identifier: bobTab)
                try await app.contextMenuItem(title: "Close Tab")
                try await app.waitForAbsence(identifier: bobTab)
            }
        }

        @Test(.enabled(
            if: AppAccessor.appBundleExists && AppAccessor.isAccessibilityTrusted && CLIProcess.binaryExists,
            "Ducko.app missing, AX trust not granted, or DuckoCLI binary missing"
        ))
        @MainActor func `a drag that starts on a tab's close button neither moves nor closes a tab`() async throws {
            try await UISeededApp.withSeededApp { app in
                let (bobTab, carolTab) = try await Self.openTwoTabs(app: app)

                try await app.dragTabByCloseButton(bobTab, past: carolTab)

                let tabs = try await app.orderedIdentifiers(matchingPrefixes: [bobTab, carolTab], in: "chat-tab-bar")
                #expect(tabs == [bobTab, carolTab])

                // A click at the same place closes the tab, so the drag did start on the button.
                try await app.clickCloseButton(ofTab: bobTab)
                try await app.waitForAbsence(identifier: bobTab)
            }
        }

        @Test(.enabled(
            if: AppAccessor.appBundleExists && AppAccessor.isAccessibilityTrusted && CLIProcess.binaryExists,
            "Ducko.app missing, AX trust not granted, or DuckoCLI binary missing"
        ))
        @MainActor func `hiding the app while a tab is held ends the drag, and the next drag works`() async throws {
            try await UISeededApp.withSeededApp { app in
                let (bobTab, carolTab) = try await Self.openTwoTabs(app: app)
                let lastPlace = try await app.frame(identifier: carolTab)

                try await app.dragTabHidingApp(bobTab, past: carolTab)

                try await Self.waitForTabs([carolTab, bobTab], app: app)
                // A tab still held would be short of its new place.
                let released = try await app.frame(identifier: bobTab)
                #expect(abs(released.maxX - lastPlace.maxX) <= 1)

                let slip = try await app.dragTab(bobTab, past: carolTab)

                #expect(slip <= 1)
                try await Self.waitForTabs([bobTab, carolTab], app: app)
            }
        }

        /// Opens a tab for bob and then ones for eight strangers, more than the chat window fits at its default width. The
        /// last one is selected. Returns their addresses in order.
        @MainActor private static func openMoreTabsThanFit(app: AppAccessor) async throws -> [String] {
            try await openChat(app: app)
            let strangers = (1 ... 8).map { "guest\($0)@\(TestCredentials.testServerDomain)" }
            for stranger in strangers {
                try await app.openNewChat(with: stranger)
            }
            try await app.waitForElement(identifier: "chat-tab-overflow")
            return [TestCredentials.bob.jid] + strangers
        }

        @Test(.enabled(
            if: AppAccessor.appBundleExists && AppAccessor.isAccessibilityTrusted && CLIProcess.binaryExists,
            "Ducko.app missing, AX trust not granted, or DuckoCLI binary missing"
        ))
        @MainActor func `with more tabs than fit, the menu brings a tab into view and a tab held at the edge travels to the end`() async throws {
            try await UISeededApp.withSeededApp { app in
                let jids = try await Self.openMoreTabsThanFit(app: app)
                try await app.waitForTabInView("chat-tab-\(jids[8])")
                var names: [String: String] = [:]
                for jid in jids {
                    names["chat-tab-\(jid)"] = try await app.label(identifier: "chat-tab-\(jid)")
                }

                let listed = try await app.menuItemTitles(identifier: "chat-tab-overflow")

                let outOfView = try await app.tabsOutOfView()
                #expect(outOfView.contains("chat-tab-\(jids[1])"))
                #expect(listed == outOfView.compactMap { names[$0] })
                let menuLabel = try await app.label(identifier: "chat-tab-overflow")
                #expect(menuLabel == "More Tabs")

                try await app.pressMenuItem(title: jids[1], identifier: "chat-tab-overflow")
                try await app.waitForTabInView("chat-tab-\(jids[1])")
                try await app.waitForLabel(jids[1], identifier: "chat-header-title")

                try await app.dragTabToEnd("chat-tab-\(jids[1])")

                let moved = [jids[0]] + jids[2...] + [jids[1]]
                try await Self.waitForTabs(moved.map { "chat-tab-\($0)" }, app: app)
                try await app.waitForTabInView("chat-tab-\(jids[1])")
            }
        }

        @Test(.enabled(
            if: AppAccessor.appBundleExists && AppAccessor.isAccessibilityTrusted && CLIProcess.binaryExists,
            "Ducko.app missing, AX trust not granted, or DuckoCLI binary missing"
        ))
        @MainActor func `hiding the app while a held tab scrolls the bar stops the scrolling`() async throws {
            try await UISeededApp.withSeededApp { app in
                let jids = try await Self.openMoreTabsThanFit(app: app)
                let (first, last) = ("chat-tab-\(jids[0])", "chat-tab-\(jids[8])")
                try await app.pressMenuItem(title: #require(await app.label(identifier: first)), identifier: "chat-tab-overflow")
                try await app.waitForTabInView("chat-tab-\(jids[0])")
                let start = try await app.frame(identifier: last)

                try await app.dragTabToTrailingEdgeHidingApp(first)

                let stopped = await app.tabFrames()
                #expect(try #require(stopped[last]).minX < start.minX, "The bar never scrolled")
                #expect(try await app.tabsOutOfView().contains(last), "The bar scrolled all the way")
                try await Task.sleep(for: .seconds(1))
                #expect(await app.tabFrames() == stopped)
            }
        }
    }
}
