import ApplicationServices
import Carbon.HIToolbox
import DuckoXMPP
import Foundation
import Testing

extension DuckoIntegrationTests.UILayer {
    struct UIMUCTests {
        @Test(.enabled(
            if: AppAccessor.appBundleExists && AppAccessor.isAccessibilityTrusted && CLIProcess.binaryExists,
            "Ducko.app missing, AX trust not granted, or DuckoCLI binary missing"
        ))
        @MainActor func `joining a fresh room reaches the chat window`() async throws {
            try await UISeededApp.withSeededApp { app in
                _ = try await Self.joinAndUnlockRoom(app)
                try await app.waitForElement(identifier: "message-field", timeout: TestTimeout.uiElement)
            }
        }

        @Test(.enabled(
            if: AppAccessor.appBundleExists && AppAccessor.isAccessibilityTrusted && CLIProcess.binaryExists,
            "Ducko.app missing, AX trust not granted, or DuckoCLI binary missing"
        ))
        @MainActor func `messages exchanged in a room appear on both ends`() async throws {
            let bobProfile = "inttest-ui-bob-\(UUID().uuidString.prefix(8))"
            try await UISeededApp.withSeededApp { app in
                let roomJID = try await Self.joinAndUnlockRoom(app)

                try await CLIProcess.withProcess(profile: bobProfile) { bobCLI in
                    let bobREPL = try await REPLSession.start(cli: bobCLI, credentials: TestCredentials.bob)
                    await bobCLI.addCleanup { await bobREPL.terminate() }

                    // Bob joins first so live delivery wins (MUC's default
                    // history mode emits no replay request).
                    try await bobREPL.send("/join \(roomJID)")
                    _ = try await bobREPL.waitForOutput(containing: "Joined", timeout: TestTimeout.connect)

                    let body = "muc-\(UUID().uuidString.prefix(8))"
                    try await app.type(body, intoIdentifier: "message-field")
                    try await app.pressReturn(intoIdentifier: "message-field")

                    try await app.waitForDescendant(
                        role: kAXStaticTextRole as String,
                        withSubstring: body,
                        underIdentifier: "message-list",
                        timeout: TestTimeout.event
                    )

                    _ = try await bobREPL.waitForOutput(containing: body, timeout: TestTimeout.event)
                }
            }
        }

        @Test(.enabled(
            if: AppAccessor.appBundleExists && AppAccessor.isAccessibilityTrusted && CLIProcess.binaryExists,
            "Ducko.app missing, AX trust not granted, or DuckoCLI binary missing"
        ))
        @MainActor func `participant sidebar lists current occupants`() async throws {
            let bobProfile = "inttest-ui-bob-\(UUID().uuidString.prefix(8))"
            try await UISeededApp.withSeededApp { app in
                let roomJID = try await Self.joinAndUnlockRoom(app)

                // Sidebar is hidden by default — toggle it on.
                try await app.click(identifier: "toggle-participant-sidebar")
                try await app.waitForElement(identifier: "participant-sidebar", timeout: TestTimeout.uiElement)

                try await app.waitForDescendant(
                    role: kAXStaticTextRole as String,
                    withSubstring: "alice",
                    underIdentifier: "participant-sidebar"
                )

                try await CLIProcess.withProcess(profile: bobProfile) { bobCLI in
                    let bobREPL = try await REPLSession.start(cli: bobCLI, credentials: TestCredentials.bob)
                    await bobCLI.addCleanup { await bobREPL.terminate() }

                    try await bobREPL.send("/join \(roomJID)")
                    _ = try await bobREPL.waitForOutput(containing: "Joined", timeout: TestTimeout.connect)

                    try await app.waitForDescendant(
                        role: kAXStaticTextRole as String,
                        withSubstring: "bob",
                        underIdentifier: "participant-sidebar",
                        timeout: TestTimeout.event
                    )
                }
            }
        }

        @Test(.enabled(
            if: AppAccessor.appBundleExists && AppAccessor.isAccessibilityTrusted && CLIProcess.binaryExists,
            "Ducko.app missing, AX trust not granted, or DuckoCLI binary missing"
        ))
        @MainActor func `participant context menu offers change nickname for self`() async throws {
            try await UISeededApp.withSeededApp { app in
                let roomJID = try await Self.joinAndUnlockRoom(app)

                try await app.activateWindow(named: Self.windowTitle(of: roomJID))

                try await app.click(identifier: "toggle-participant-sidebar")
                try await app.waitForElement(identifier: "participant-sidebar", timeout: TestTimeout.uiElement)

                // `Change Nickname…` appears only on the self row, and Alice joined as "alice".
                // `kAXShowMenuAction` on the row's identified group opens its `.contextMenu`.
                try await app.waitForElement(identifier: "participant-row-alice", timeout: TestTimeout.uiElement)
                try await app.rightClick(identifier: "participant-row-alice")
                try await app.contextMenuItem(title: "Change Nickname…")

                let newNickname = "alice-\(UUID().uuidString.prefix(4))"
                try await app.waitForElement(identifier: "change-nickname-field", timeout: TestTimeout.uiElement)
                try await app.clearAndType(newNickname, intoIdentifier: "change-nickname-field")
                try await app.click(identifier: "change-nickname-button")

                // The sheet stays open until the room confirms the rename, for at most its 5-second wait.
                try await app.waitForAbsence(identifier: "change-nickname-field", timeout: TestTimeout.event)

                try await app.waitForDescendant(
                    role: kAXStaticTextRole as String,
                    withSubstring: newNickname,
                    underIdentifier: "participant-sidebar",
                    timeout: TestTimeout.event
                )
            }
        }

        @Test(.enabled(
            if: AppAccessor.appBundleExists && AppAccessor.isAccessibilityTrusted && CLIProcess.binaryExists,
            "Ducko.app missing, AX trust not granted, or DuckoCLI binary missing"
        ))
        @MainActor func `room subject can be edited via the pencil`() async throws {
            try await UISeededApp.withSeededApp { app in
                let roomJID = try await Self.joinAndUnlockRoom(app)

                // Make Chat the key window so its SwiftUI controls respond to
                // kAXPress (the pinned Contacts window otherwise keeps key).
                try await app.setWindowMinimized(named: "Contacts", true)
                try await app.activateWindow(named: Self.windowTitle(of: roomJID))

                let topic = "topic-\(UUID().uuidString.prefix(6))"
                try await app.click(identifier: "room-topic-edit-button")
                try await app.waitForElement(identifier: "room-topic-field")
                try await app.clickAndType(topic, intoIdentifier: "room-topic-field")
                try await app.waitForValue(topic, identifier: "room-topic-field")
                try await app.click(identifier: "room-topic-save-button")

                try await app.waitForValue(topic, identifier: "room-topic-text", timeout: TestTimeout.event)
            }
        }

        @Test(.enabled(
            if: AppAccessor.appBundleExists && AppAccessor.isAccessibilityTrusted && CLIProcess.binaryExists,
            "Ducko.app missing, AX trust not granted, or DuckoCLI binary missing"
        ))
        @MainActor func `destroying a room removes it, and its history only when asked to`() async throws {
            try await UISeededApp.withSeededApp { app in
                for (button, keepsHistory) in [("Destroy Room and Delete Chat History", false), ("Destroy Room Only", true)] {
                    let roomJID = try await Self.joinAndUnlockRoom(app)
                    let body = "muc-\(UUID().uuidString.prefix(8))"
                    try await app.type(body, intoIdentifier: "message-field")
                    try await app.pressReturn(intoIdentifier: "message-field")
                    try await app.pollUntil(timeout: TestTimeout.event) { try await Self.isInHistory(body, of: roomJID, app: app) }

                    let window = try await app.openRoomSettings(roomJID)
                    try await app.click(identifier: "room-settings-destroy")
                    // The window closes once the room is destroyed and its history kept or deleted.
                    try await app.clickConfirmationDialogButton(dialogText: "permanently destroys", buttonLabel: button)
                    try await app.waitForAbsence(identifier: window, timeout: TestTimeout.event)
                    try await app.waitForAbsence(identifier: "room-row-\(roomJID)", timeout: TestTimeout.event)
                    #expect(try await Self.isInHistory(body, of: roomJID, app: app) == keepsHistory, Comment(rawValue: button))
                }
            }
        }

        @Test(.enabled(
            if: AppAccessor.appBundleExists && AppAccessor.isAccessibilityTrusted && CLIProcess.binaryExists,
            "Ducko.app missing, AX trust not granted, or DuckoCLI binary missing"
        ))
        @MainActor func `joining a destroyed room's replacement from the banner opens its chat`() async throws {
            try await TestHarness.withHarness { harness in
                try await harness.setUp(accounts: ["bob": TestCredentials.bob])
                let room = try await harness.createEphemeralRoom(using: "bob")
                let replacement = try await harness.createEphemeralRoom(using: "bob")
                let bobMUC = try await harness.module(MUCModule.self, for: "bob")

                try await UISeededApp.withSeededApp { app in
                    try await app.waitForContactRow(TestCredentials.bob)
                    try await Self.submitJoin(of: room.description, app: app)
                    try await app.waitForElement(identifier: "chat-tab-\(room)", timeout: TestTimeout.connect)
                    try await app.waitForAbsence(identifier: "join-room-window")
                    try await app.activateWindow(named: Self.windowTitle(of: room.description))

                    try await bobMUC.destroyRoom(room, alternateVenue: replacement)
                    try await app.waitForElement(identifier: "room-join-replacement-button", timeout: TestTimeout.event)
                    try await app.click(identifier: "room-join-replacement-button")
                    try await app.waitForElement(identifier: "join-room-button")
                    try await app.click(identifier: "join-room-button")

                    try await app.pollUntil(timeout: TestTimeout.connect) {
                        await app.windowTitles().contains(Self.windowTitle(of: replacement.description))
                    }
                    try await app.waitForAbsence(identifier: "join-room-button")
                }
            }
        }

        @Test(.enabled(
            if: AppAccessor.appBundleExists && AppAccessor.isAccessibilityTrusted && CLIProcess.binaryExists,
            "Ducko.app missing, AX trust not granted, or DuckoCLI binary missing"
        ))
        @MainActor func `an invitation that comes back shows in Contacts`() async throws {
            try await UISeededApp.withSeededApp { app in
                let roomJID = try await Self.joinAndUnlockRoom(app)
                let stranger = TestCredentials.makeUnreachableAddress()

                try await app.activateWindow(named: "Contacts")
                try await app.rightClick(identifier: "room-row-\(roomJID)")
                try await app.contextMenuItem(title: "Invite User…")
                try await app.waitForElement(identifier: "invite-user-jid-field")
                try await app.clearAndType(stranger, intoIdentifier: "invite-user-jid-field")
                try await app.click(identifier: "invite-user-button")

                // The notice's plain text has invisible break points inside a long address. Its label has none.
                try await app.waitForText(Regex(verbatim: stranger), underIdentifier: "roster-notice", timeout: TestTimeout.event)
            }
        }

        @Test(.enabled(
            if: AppAccessor.appBundleExists && AppAccessor.isAccessibilityTrusted && CLIProcess.binaryExists,
            "Ducko.app missing, AX trust not granted, or DuckoCLI binary missing"
        ))
        @MainActor func `Members sets a role only on Save`() async throws {
            let bob = TestCredentials.bob.jid
            try await UISeededApp.withSeededApp { app in
                let roomJID = try await Self.joinAndUnlockRoom(app)

                // A second client of Alice's account seeds Bob as a member and reads the room's lists from the server.
                try await CLIProcess.withProcess { cli in
                    try await cli.seedAccount(TestCredentials.alice)
                    _ = try await Self.roomRecords(after: ["/affiliate \(bob) member"], in: roomJID, cli: cli)

                    var window = try await app.openRoomSettings(roomJID)
                    try await Self.pickRole("Banned", for: bob, in: window, app: app)
                    #expect(try await !Self.outcasts(of: roomJID, cli: cli).contains(bob))

                    try await app.clickDescendantButton(label: "Cancel", underIdentifier: window)
                    try await app.waitForAbsence(identifier: window)
                    #expect(try await !Self.outcasts(of: roomJID, cli: cli).contains(bob))

                    window = try await app.openRoomSettings(roomJID)
                    try await Self.pickRole("Banned", for: bob, in: window, app: app)
                    try await app.clickDescendantButton(label: "Save", underIdentifier: window)
                    try await app.waitForAbsence(identifier: window, timeout: TestTimeout.event)
                    #expect(try await Self.outcasts(of: roomJID, cli: cli).contains(bob))
                }
            }
        }

        @Test(.enabled(
            if: AppAccessor.appBundleExists && AppAccessor.isAccessibilityTrusted && CLIProcess.binaryExists,
            "Ducko.app missing, AX trust not granted, or DuckoCLI binary missing"
        ), .enabled(if: TestCredentials.isPublicRoomAvailable, TestCredentials.skipReason("DUCKO_TEST_PUBLIC_ROOM and DUCKO_TEST_PUBLIC_ROOM_NAME")))
        @MainActor func `a new room's settings keep the keyboard, and joining an existing room gives it to the chat`() async throws {
            try await UISeededApp.withSeededApp { app in
                try await app.waitForContactRow(TestCredentials.bob)

                // The chat window is closed at first, then in the Dock, then behind Contacts.
                let chat = try await Self.createRoomAndCheckWindowOrder(app)
                try await app.setWindowMinimized(named: chat, true)
                try await Self.createRoomAndCheckWindowOrder(app)
                try await app.activateWindow(named: "Contacts")
                try await Self.createRoomAndCheckWindowOrder(app)

                try await Self.submitJoin(of: TestCredentials.publicRoom.jid, app: app)
                try await app.waitForKeyboardFocus(identifier: "message-field", timeout: TestTimeout.connect)
            }
        }

        @Test(.enabled(
            if: AppAccessor.appBundleExists && AppAccessor.isAccessibilityTrusted && CLIProcess.binaryExists,
            "Ducko.app missing, AX trust not granted, or DuckoCLI binary missing"
        ))
        @MainActor func `cancelling a new room's settings unlocks it`() async throws {
            try await UISeededApp.withSeededApp { app in
                let roomJID = try await Self.joinNewRoom(app)
                let window = try await app.waitForRoomSettings(roomJID)

                try await app.clickDescendantButton(label: "Cancel", underIdentifier: window)
                try await app.waitForAbsence(identifier: window)

                try await Self.expectBobCanJoin(roomJID)
            }
        }

        @Test(.enabled(
            if: AppAccessor.appBundleExists && AppAccessor.isAccessibilityTrusted && CLIProcess.binaryExists,
            "Ducko.app missing, AX trust not granted, or DuckoCLI binary missing"
        ))
        @MainActor func `closing a new room's settings with the window button unlocks it`() async throws {
            try await UISeededApp.withSeededApp { app in
                let roomJID = try await Self.joinNewRoom(app)
                let window = try await app.waitForRoomSettings(roomJID)

                try await app.closeWindow(containing: window)
                try await app.waitForAbsence(identifier: window)

                try await Self.expectBobCanJoin(roomJID)
            }
        }

        @Test(.enabled(
            if: AppAccessor.appBundleExists && AppAccessor.isAccessibilityTrusted && CLIProcess.binaryExists,
            "Ducko.app missing, AX trust not granted, or DuckoCLI binary missing"
        ))
        @MainActor func `picking Room Settings twice reuses one window`() async throws {
            try await UISeededApp.withSeededApp { app in
                let roomJID = try await Self.joinAndUnlockRoom(app)

                let window = try await app.openRoomSettings(roomJID)
                try await app.activateWindow(named: "Contacts")
                try await app.rightClick(identifier: "room-row-\(roomJID)")
                try await app.contextMenuItem(title: "Room Settings…")
                // The second choice brings the open window forward.
                try await app.pollUntil(timeout: TestTimeout.uiElement) { await app.focusedWindowTitle()?.hasSuffix(" Settings") == true }
                // A second window would take a moment to open.
                try await Task.sleep(for: .seconds(1))
                #expect(await app.windowTitles().filter { $0.hasSuffix(" Settings") }.count == 1)

                try await app.clickDescendantButton(label: "Cancel", underIdentifier: window)
                try await app.waitForAbsence(identifier: window)
            }
        }

        // MARK: - Helpers

        /// Joins a fresh room and saves the Settings window the join opens, so the room is unlocked. Returns the room
        /// JID for the test body, with the room's chat window in front.
        @MainActor private static func joinAndUnlockRoom(_ app: AppAccessor) async throws -> String {
            let roomJID = try await joinNewRoom(app)
            let window = try await app.waitForRoomSettings(roomJID)
            // SwiftUI's `.accessibilityIdentifier` on a `Button` carrying `.keyboardShortcut(.defaultAction)` is not
            // reliably bridged to the AX button on macOS 26, so Save is found by its title within the window.
            try await app.clickDescendantButton(label: "Save", underIdentifier: window)
            try await app.waitForAbsence(identifier: window, timeout: TestTimeout.event)

            try await app.activateWindow(named: windowTitle(of: roomJID))
            return roomJID
        }

        /// Creates a room through Join Room and checks that its Settings window has the keyboard, with the chat window right
        /// behind it. Then cancels the Settings window. Returns the chat window's title.
        @discardableResult
        @MainActor private static func createRoomAndCheckWindowOrder(_ app: AppAccessor) async throws -> String {
            let roomJID = newRoomJID()
            let chat = windowTitle(of: roomJID)
            try await submitJoin(of: roomJID, app: app)
            // Until the order has been checked, only window titles are read: resolving an element could raise its window.
            try await app.pollUntil(timeout: TestTimeout.connect) { @Sendable in
                let titles = await app.windowTitles()
                return titles.contains(chat) && titles.contains("\(chat) Settings") && !titles.contains("Join Room")
            }
            // The app keeps putting the chat window back for a second after the join.
            try await Task.sleep(for: .milliseconds(1500))
            #expect(await app.focusedWindowTitle() == "\(chat) Settings")
            #expect(await app.windowTitles().prefix(2) == ["\(chat) Settings", chat])

            let window = try await app.waitForRoomSettings(roomJID)
            try await app.clickDescendantButton(label: "Cancel", underIdentifier: window)
            try await app.waitForAbsence(identifier: window)
            return chat
        }

        /// A fresh room has no display name, so its chat window is titled with the local part of the room JID.
        private static func windowTitle(of roomJID: String) -> String {
            String(roomJID.prefix { $0 != "@" })
        }

        /// Creates a fresh room through Join Room, which leaves it locked until its configuration is submitted.
        /// Returns the room JID once its chat window is up.
        @MainActor private static func joinNewRoom(_ app: AppAccessor) async throws -> String {
            let roomJID = newRoomJID()
            try await app.waitForContactRow(TestCredentials.bob)
            try await submitJoin(of: roomJID, app: app)

            // The join opens the room's Room Settings with the chat window behind it, and closes the
            // Join Room window. message-field marks the chat window as open (the participant sidebar
            // is hidden by default).
            try await app.waitForElement(identifier: "message-field", timeout: TestTimeout.connect)
            try await app.waitForAbsence(identifier: "join-room-window")
            return roomJID
        }

        private static func newRoomJID() -> String {
            // Lowercase the localpart: JID normalization lowercases it, so the
            // `room-row-{jid}` identifier (built from the normalized conversation
            // JID) would otherwise mismatch a mixed-case generated suffix.
            "inttest-ui-\(UUID().uuidString.prefix(8).lowercased())@\(TestCredentials.mucService)"
        }

        /// Fills in the Join Room window for `roomJID` and presses Join, without waiting for the join.
        @MainActor private static func submitJoin(of roomJID: String, app: AppAccessor) async throws {
            // Join Room… (File menu, ⌘⇧N) opens the Join Room window from any window.
            try await app.pressKey(CGKeyCode(kVK_ANSI_N), modifiers: [.maskCommand, .maskShift])
            try await app.waitForElement(identifier: "join-room-window", timeout: TestTimeout.uiElement)
            try await app.type(roomJID, intoIdentifier: "room-jid-field")
            try await app.type("alice", intoIdentifier: "room-nickname-field")
            try await app.click(identifier: "join-room-button")
        }

        /// Whether the chat history the app keeps for `roomJID` holds `body`, as a CLI on the app's own profile reads it.
        @MainActor private static func isInHistory(_ body: String, of roomJID: String, app: AppAccessor) async throws -> Bool {
            let output = try await CLIProcess(profile: app.profile).run(["history", roomJID, "--output", "plain"])
            try #require(output.exitCode == 0, Comment(rawValue: output.stderr))
            return output.stdout.contains(body)
        }

        /// Switches `window` to Members and picks `role` in `jid`'s role pop-up.
        @MainActor private static func pickRole(_ role: String, for jid: String, in window: String, app: AppAccessor) async throws {
            try await app.clickRoomSettingsTab("Members", in: window)
            try await app.waitForElement(identifier: "affiliation-role-\(jid)")
            try await app.pickPopUpItem(title: role, identifier: "affiliation-role-\(jid)")
        }

        /// Bob joins `roomJID` from the REPL, which a room still locked for its configuration refuses.
        @MainActor private static func expectBobCanJoin(_ roomJID: String) async throws {
            try await CLIProcess.withProcess(profile: "inttest-ui-bob-\(UUID().uuidString.prefix(8))") { bobCLI in
                let bobREPL = try await REPLSession.start(cli: bobCLI, credentials: TestCredentials.bob)
                await bobCLI.addCleanup { await bobREPL.terminate() }
                try await bobREPL.send("/join \(roomJID)")
                _ = try await bobREPL.waitForOutput(containing: "Joined", timeout: TestTimeout.connect)
            }
        }

        /// The addresses `roomJID` bans, as the server lists them to Alice's client in `cli`. Fails unless the client
        /// printed the banned list or its empty result, and on any error, so a failed query never reads as no bans.
        @MainActor private static func outcasts(of roomJID: String, cli: CLIProcess) async throws -> [String] {
            var jids: [String] = []
            var isListed = false
            // A loop rather than a `filter` closure, which crashes the compiler over these records.
            for record in try await roomRecords(after: ["/affiliations banned"], in: roomJID, cli: cli) {
                try #require(record["type"] != "error", Comment(rawValue: "\(record)"))
                guard record["affiliation"] == "outcast" else { continue }
                switch record["type"] {
                case "affiliation_group", "affiliations_empty": isListed = true
                case "affiliation": if let jid = record["jid"] { jids.append(jid) }
                default: break
                }
            }
            try #require(isListed, "The client printed neither the banned list nor its empty result")
            return jids
        }

        /// The JSON records the REPL prints for `commands`, sent in `roomJID` by Alice's client in `cli`. The client
        /// joins under its own nickname, so the app's occupant stays in the room.
        @MainActor private static func roomRecords(after commands: [String], in roomJID: String, cli: CLIProcess) async throws -> [[String: String]] {
            let stdin = (["/join \(roomJID) alice-cli"] + commands).map { $0 + "\n" }.joined()
            let output = try await cli.run(["interactive", "--output", "json"], stdin: stdin)
            try #require(output.exitCode == 0, Comment(rawValue: output.stderr))
            return try output.jsonRecords()
        }
    }
}
