import Carbon.HIToolbox
import DuckoCore
import DuckoData
import DuckoXMPP
import Foundation
import SwiftData
import Testing

extension DuckoIntegrationTests.UILayer {
    @Suite(.enabled(
        if: AppAccessor.appBundleExists && AppAccessor.isAccessibilityTrusted,
        "Debug Ducko.app or accessibility trust unavailable"
    ))
    struct UIRosterOutcomeTests {
        @Test(arguments: ["add", "menu", "shortcut", "info", "rejection", "script", "script-info"])
        @MainActor func `roster outcomes remain visible and can be dismissed`(entry: String) async throws {
            let server = UIRosterLoopbackServer()
            let port = try await server.start()
            let profile = "inttest-ui-\(UUID().uuidString.prefix(8))"
            do {
                try await seed(profile: profile, port: port)
                if entry == "rejection" { await server.rejectMutation() }
                try await AppAccessor.withAppAccessor(profile: profile) { app in
                    try await app.waitForElement(identifier: "contact-row-bob@example.com")
                    try await exercise(entry, app: app)
                }
                await server.stop()
            } catch {
                await server.stop()
                await CLIProcess.removeProfileDirectory(profile: profile)
                throw error
            }
        }

        @Test
        @MainActor func `cancelled removal keeps the contact and hiding it clears the selection`() async throws {
            let server = UIRosterLoopbackServer()
            let port = try await server.start()
            let profile = "inttest-ui-\(UUID().uuidString.prefix(8))"
            do {
                try await seed(profile: profile, port: port)
                try await AppAccessor.withAppAccessor(profile: profile) { app in
                    try await app.waitForElement(identifier: "contact-row-bob@example.com")
                    try await app.selectRow(identifier: "contact-row-bob@example.com")
                    try await app.pressKey(CGKeyCode(kVK_Delete), modifiers: .maskCommand)
                    try await app.clickConfirmationDialogButton(dialogText: "Remove Bob?", buttonLabel: "Cancel")
                    try await app.waitForElement(identifier: "contact-row-bob@example.com")
                    // The server acknowledges a removal without pushing it back, so Bob staying visible alone
                    // wouldn't prove Cancel sent nothing.
                    try await Task.sleep(for: .seconds(1))
                    #expect(await !server.mutated)

                    // Hiding the selected offline contact moves the table selection without a click.
                    try await app.pressKey(CGKeyCode(kVK_ANSI_H), modifiers: [.maskCommand, .maskShift])
                    try await app.waitForAbsence(identifier: "contact-row-bob@example.com")
                    try await app.pressKey(CGKeyCode(kVK_Delete), modifiers: .maskCommand)
                    try await Task.sleep(for: .seconds(1))
                    try await app.waitForSheetDismissed(timeout: .seconds(1))

                    try await app.pressKey(CGKeyCode(kVK_ANSI_H), modifiers: [.maskCommand, .maskShift])
                    try await app.waitForElement(identifier: "contact-row-bob@example.com")
                }
                await server.stop()
            } catch {
                await server.stop()
                await CLIProcess.removeProfileDirectory(profile: profile)
                throw error
            }
        }

        /// An add answered after its window closed reports through Contacts and leaves a reopened Add Contact alone.
        /// The reopened window starts with empty fields and no add in progress. Once it has an add of its own, the old
        /// answer neither closes it, nor shows it the old error, nor ends its add's progress. Only its own add's answer
        /// does that.
        @Test(arguments: [false, true])
        @MainActor func `add answered after its window closed leaves the reopened window alone`(rejected: Bool) async throws {
            let server = UIRosterLoopbackServer()
            let port = try await server.start()
            let profile = "inttest-ui-\(UUID().uuidString.prefix(8))"
            do {
                try await seed(profile: profile, port: port)
                await server.holdMutations(2)
                if rejected { await server.rejectMutation() }
                try await AppAccessor.withAppAccessor(profile: profile) { app in
                    try await app.waitForElement(identifier: "contact-row-bob@example.com")
                    try await app.makeChatWindowKey()
                    try await app.pressKey(CGKeyCode(kVK_ANSI_D), modifiers: .maskCommand)
                    try await app.waitForElement(identifier: "add-contact-window")
                    try await app.clearAndType("carol@example.com", intoIdentifier: "add-contact-jid-field")
                    try await app.click(identifier: "add-contact-button")
                    try await app.pollUntil(timeout: TestTimeout.uiElement) { await server.heldMutationCount == 1 }
                    try await app.pollUntil(timeout: TestTimeout.uiElement) { try await app.isInProgress(identifier: "add-contact-button") }
                    try await expectBusyAddButton(app)

                    try await app.pressKey(CGKeyCode(kVK_Escape), modifiers: [])
                    try await app.waitForAbsence(identifier: "add-contact-window")
                    try await app.pressKey(CGKeyCode(kVK_ANSI_D), modifiers: .maskCommand)
                    try await app.waitForElement(identifier: "add-contact-window")
                    #expect(try await app.value(identifier: "add-contact-jid-field")?.isEmpty != false)
                    #expect(try await app.value(identifier: "add-contact-name-field")?.isEmpty != false)
                    try await app.clearAndType("dave@example.com", intoIdentifier: "add-contact-jid-field")
                    try await app.pollUntil(timeout: TestTimeout.uiElement) { try await app.isEnabled(identifier: "add-contact-button") }

                    try await app.click(identifier: "add-contact-button")
                    try await app.pollUntil(timeout: TestTimeout.uiElement) { await server.heldMutationCount == 2 }
                    try await app.pollUntil(timeout: TestTimeout.uiElement) { try await app.isInProgress(identifier: "add-contact-button") }

                    // Contacts shows the first add's outcome either way, rejected or left unconfirmed by the server's
                    // missing push. An add that ignored the opening would close the reopened window, show it the error,
                    // or end the second add's progress right after.
                    await server.releaseMutation()
                    try await app.waitForElement(identifier: "roster-notice")
                    try await Task.sleep(for: .seconds(1))
                    try await app.waitForElement(identifier: "add-contact-window", timeout: .seconds(1))
                    try await app.waitForAbsence(identifier: "add-contact-error", timeout: .seconds(1))
                    #expect(try await app.value(identifier: "add-contact-jid-field") == "dave@example.com")
                    #expect(try await app.isInProgress(identifier: "add-contact-button"))
                    #expect(await server.heldMutationCount == 1)

                    // The second add answers its own opening: a rejection keeps the window open with the error and
                    // ends the add's progress, and an add left unconfirmed closes the window.
                    await server.releaseMutation()
                    if rejected {
                        try await app.waitForElement(identifier: "add-contact-error")
                        try await expectAddButtonEnabledAgain(app)
                    } else {
                        try await app.waitForAbsence(identifier: "add-contact-window")
                    }
                }
                await server.stop()
            } catch {
                await server.stop()
                await CLIProcess.removeProfileDirectory(profile: profile)
                throw error
            }
        }

        /// The New Group window shows a refusal while it is open, and once it closed, Contacts shows it instead.
        @Test(arguments: [false, true])
        @MainActor func `a refused New Group change shows in the window while it is open, else in Contacts`(closesFirst: Bool) async throws {
            let server = UIRosterLoopbackServer()
            let port = try await server.start()
            let profile = "inttest-ui-\(UUID().uuidString.prefix(8))"
            do {
                try await seed(profile: profile, port: port)
                await server.rejectMutation()
                if closesFirst { await server.holdMutations(1) }
                try await AppAccessor.withAppAccessor(profile: profile) { app in
                    try await app.waitForElement(identifier: "contact-row-bob@example.com")
                    try await openNewGroup(app)
                    try await app.clearAndType("Work", intoIdentifier: "new-group-field")
                    try await app.click(identifier: "new-group-button")
                    if closesFirst {
                        try await app.pollUntil(timeout: TestTimeout.uiElement) { await server.heldMutationCount == 1 }
                        try await app.pressKey(CGKeyCode(kVK_Escape), modifiers: [])
                        try await app.waitForAbsence(identifier: "new-group-field")
                        await server.releaseMutation()
                        try await app.waitForElement(identifier: "roster-notice")
                    } else {
                        try await app.waitForElement(identifier: "new-group-error")
                        #expect(try await app.value(identifier: "new-group-error")?.isEmpty == false)
                        try await app.waitForElement(identifier: "new-group-field")
                    }
                }
                await server.stop()
            } catch {
                await server.stop()
                await CLIProcess.removeProfileDirectory(profile: profile)
                throw error
            }
        }

        /// A New Group change answered after its window closed reports through Contacts and leaves a reopened window
        /// alone. The reopened window submits nothing, since a second change to the contact is refused while the first
        /// is still saving.
        @Test
        @MainActor func `New Group answered after its window closed leaves the reopened window alone`() async throws {
            let server = UIRosterLoopbackServer()
            let port = try await server.start()
            let profile = "inttest-ui-\(UUID().uuidString.prefix(8))"
            do {
                try await seed(profile: profile, port: port)
                await server.holdMutations(1)
                try await AppAccessor.withAppAccessor(profile: profile) { app in
                    try await app.waitForElement(identifier: "contact-row-bob@example.com")
                    try await openNewGroup(app)
                    try await app.clearAndType("Work", intoIdentifier: "new-group-field")
                    try await app.click(identifier: "new-group-button")
                    try await app.pollUntil(timeout: TestTimeout.uiElement) { await server.heldMutationCount == 1 }
                    try await app.pressKey(CGKeyCode(kVK_Escape), modifiers: [])
                    try await app.waitForAbsence(identifier: "new-group-field")

                    try await openNewGroup(app)
                    #expect(try await app.value(identifier: "new-group-field")?.isEmpty != false)
                    try await app.clearAndType("Family", intoIdentifier: "new-group-field")

                    // The first change ends unconfirmed, since the server pushes nothing back, which Contacts reports.
                    // A change that ignored the opening would close the reopened window or show it the outcome.
                    await server.releaseMutation()
                    try await app.waitForElement(identifier: "roster-notice")
                    try await Task.sleep(for: .seconds(1))
                    try await app.waitForElement(identifier: "new-group-field", timeout: .seconds(1))
                    try await app.waitForAbsence(identifier: "new-group-error", timeout: .seconds(1))
                    #expect(try await app.value(identifier: "new-group-field") == "Family")
                    #expect(try await app.isEnabled(identifier: "new-group-button"))
                }
                await server.stop()
            } catch {
                await server.stop()
                await CLIProcess.removeProfileDirectory(profile: profile)
                throw error
            }
        }

        /// The busy button stays a button that names its action, with no spinner of its own for VoiceOver.
        private func expectBusyAddButton(_ app: AppAccessor) async throws {
            #expect(try await app.taskButtonState(identifier: "add-contact-button") == AppAccessor.TaskButtonState(
                role: "AXButton", label: "Add Contact", isEnabled: false, value: "In progress", hasBusyIndicator: false
            ))
        }

        /// Once the add is answered, the button is enabled again and its "In progress" value is cleared.
        private func expectAddButtonEnabledAgain(_ app: AppAccessor) async throws {
            try await app.pollUntil(timeout: TestTimeout.uiElement) { try await app.isEnabled(identifier: "add-contact-button") }
            #expect(try await app.taskButtonState(identifier: "add-contact-button").value?.isEmpty != false)
        }

        private func openNewGroup(_ app: AppAccessor) async throws {
            try await app.rightClick(identifier: "contact-row-bob@example.com")
            try await app.contextMenuItem(identifier: "contact-context-new-group")
            try await app.waitForElement(identifier: "new-group-field")
        }

        private func exercise(_ entry: String, app: AppAccessor) async throws {
            switch entry {
            case "add", "rejection", "script":
                // Add Contact works from any window, so it starts from the chat window.
                try await app.makeChatWindowKey()
                try await app.pressKey(CGKeyCode(kVK_ANSI_D), modifiers: .maskCommand)
                try await app.waitForElement(identifier: "add-contact-window")
                try await app.clearAndType("carol@example.com", intoIdentifier: "add-contact-jid-field")
                try await app.click(identifier: "add-contact-button")
                if entry == "rejection" {
                    try await app.waitForElement(identifier: "add-contact-error")
                    #expect(try await app.value(identifier: "add-contact-error")?.isEmpty == false)
                    try await app.waitForElement(identifier: "add-contact-jid-field")
                    try await app.pressKey(CGKeyCode(kVK_Escape), modifiers: [])
                    try await app.waitForAbsence(identifier: "add-contact-window")
                    return
                }
                try await app.waitForAbsence(identifier: "add-contact-window")
            case "menu":
                try await app.rightClick(identifier: "contact-row-bob@example.com")
                try await app.contextMenuItem(identifier: "contact-context-remove")
                try await app.clickConfirmationDialogButton(dialogText: "Remove Bob?", buttonLabel: "Remove Contact")
            case "shortcut":
                try await app.selectRow(identifier: "contact-row-bob@example.com")
                try await app.pressKey(CGKeyCode(kVK_Delete), modifiers: .maskCommand)
                try await app.clickConfirmationDialogButton(dialogText: "Remove Bob?", buttonLabel: "Remove Contact")
            case "info", "script-info":
                try await app.rightClick(identifier: "contact-row-bob@example.com")
                try await app.contextMenuItem(title: "Get Info")
                try await app.waitForElement(identifier: "contact-info-remove")
                try await app.click(identifier: "contact-info-remove")
                try await app.clickSheetButton(label: "Remove Contact")
                try await app.waitForSheetDismissed()
            default:
                Issue.record("Unknown entry point")
            }
            let notice = entry.hasSuffix("info") ? "contact-info-roster-notice" : "roster-notice"
            try await app.waitForElement(identifier: notice)
            try await app.waitForDescendantButton(label: "Dismiss notice", underIdentifier: notice)
            if entry.hasPrefix("script") {
                #expect(try await app.runRosterNoticeScript(target: entry == "script-info" ? "info" : "contacts") == 0)
                try await app.waitForAbsence(identifier: notice)
            } else {
                try await app.pressKey(CGKeyCode(kVK_Escape), modifiers: [])
                // An Escape sent right after a dialog or sheet closes can be dropped. The menu case did so in about one
                // run in ten in the Lume VM, and a second Escape dismissed the notice at once.
                do {
                    try await app.waitForAbsence(identifier: notice, timeout: .seconds(2))
                } catch TestHarnessError.timeout {
                    try await app.pressKey(CGKeyCode(kVK_Escape), modifiers: [])
                    try await app.waitForAbsence(identifier: notice)
                }
            }
        }

        private func seed(profile: String, port: UInt16) async throws {
            let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appending(path: "Ducko-Dev-\(profile)")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let container = try ModelContainer(for: ModelContainerFactory.schema, configurations: [ModelConfiguration(url: directory.appending(path: "default.store"))])
            let store = SwiftDataPersistenceStore(modelContainer: container)
            let account = try Account(id: UUID(), jid: #require(BareJID.parse("alice@example.com")), isEnabled: true, connectOnLaunch: true, host: "127.0.0.1", port: Int(port), requireTLS: false, allowsPLAIN: true, createdAt: Date())
            try await store.saveAccount(account)
            FileCredentialStore(fileURL: directory.appending(path: "credentials.json")).savePassword("local-fixture", for: account.jid.description)
        }
    }
}
