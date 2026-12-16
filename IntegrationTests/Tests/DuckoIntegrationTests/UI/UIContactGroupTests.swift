import Carbon.HIToolbox
import Foundation
import Testing

extension DuckoIntegrationTests.UILayer {
    /// Regrouping a contact by dragging their row onto a group's header or another group's contact row, and from the
    /// row's context menu. Bob starts in Friends and Work and Carol in Family, so all three headers show. Membership is
    /// read from Contact Info.
    @Suite(.enabled(
        if: AppAccessor.appBundleExists && AppAccessor.isAccessibilityTrusted && CLIProcess.binaryExists,
        "Ducko.app missing, AX trust not granted, or DuckoCLI binary missing"
    ))
    struct UIContactGroupTests {
        private static var bob: String {
            TestCredentials.bob.jid
        }

        @Test
        @MainActor func `a drag onto a group the contact has is refused, and onto another moves the row's group there`() async throws {
            try await withGroupedRoster { app in
                try await app.dragContactRow(jid: Self.bob, fromGroup: "Friends", ontoGroupHeader: "Work", option: false)
                try await Task.sleep(for: .seconds(1))
                try await Self.expectGroups(["Friends", "Work"], in: app)

                try await app.dragContactRow(jid: Self.bob, fromGroup: "Friends", ontoGroupHeader: "Family", option: false)
                try await Self.expectGroups(["Work", "Family"], in: app)
            }
        }

        @Test
        @MainActor func `a drag from the second group's row moves that group and keeps the first`() async throws {
            try await withGroupedRoster { app in
                try await app.dragContactRow(jid: Self.bob, fromGroup: "Work", ontoGroupHeader: "Family", option: false)
                try await Self.expectGroups(["Friends", "Family"], in: app)
            }
        }

        /// Carol is Family's last row, so the lower edge of her row borders the next section. A drop there must still
        /// land in Family.
        @Test
        @MainActor func `a drop on the lower edge of a contact row moves the row's group into that row's group`() async throws {
            try await withGroupedRoster { app in
                try await app.dragContactRow(jid: Self.bob, fromGroup: "Work", ontoLowerEdgeOfRowOf: TestCredentials.carol.jid, inGroup: "Family", option: false)
                try await Self.expectGroups(["Friends", "Family"], in: app)
            }
        }

        @Test
        @MainActor func `an Option-drag adds the group and keeps every other one`() async throws {
            try await withGroupedRoster { app in
                try await app.dragContactRow(jid: Self.bob, fromGroup: "Friends", ontoGroupHeader: "Family", option: true)
                try await Self.expectGroups(["Friends", "Work", "Family"], in: app)
            }
        }

        @Test
        @MainActor func `Move to Group moves the row's group into the chosen one`() async throws {
            try await withGroupedRoster { app in
                try await app.rightClickContactRow(jid: Self.bob, inGroup: "Friends")
                try await app.contextMenuItem(path: ["Move to Group", "Family"])
                try await Self.expectGroups(["Work", "Family"], in: app)
            }
        }

        @Test
        @MainActor func `Add to Group adds the chosen group`() async throws {
            try await withGroupedRoster { app in
                try await app.rightClickContactRow(jid: Self.bob, inGroup: "Friends")
                try await app.contextMenuItem(path: ["Add to Group", "Family"])
                try await Self.expectGroups(["Friends", "Work", "Family"], in: app)
            }
        }

        @Test
        @MainActor func `New Group moves the row's group into a group it names`() async throws {
            try await withGroupedRoster { app in
                try await app.rightClickContactRow(jid: Self.bob, inGroup: "Friends")
                try await app.contextMenuItem(identifier: "contact-context-new-group")
                try await app.waitForElement(identifier: "new-group-field")
                try await app.clearAndType("Close Friends", intoIdentifier: "new-group-field")
                try await app.click(identifier: "new-group-button")
                try await app.waitForAbsence(identifier: "new-group-field", timeout: TestTimeout.event)
                try await Self.expectGroups(["Work", "Close Friends"], in: app)
            }
        }

        @Test
        @MainActor func `New Group refuses a group the contact already has`() async throws {
            try await withGroupedRoster { app in
                try await app.rightClickContactRow(jid: Self.bob, inGroup: "Friends")
                try await app.contextMenuItem(identifier: "contact-context-new-group")
                try await app.waitForElement(identifier: "new-group-field")
                try await app.clearAndType("Work", intoIdentifier: "new-group-field")
                try await app.click(identifier: "new-group-button")
                try await app.waitForElement(identifier: "new-group-error")
                try await app.pressKey(CGKeyCode(kVK_Escape), modifiers: [])
                try await app.waitForAbsence(identifier: "new-group-field")
                try await Self.expectGroups(["Friends", "Work"], in: app)
            }
        }

        // MARK: - Helpers

        /// Puts Bob in Friends and Work and Carol in Family through a second client of Alice's account, then runs
        /// `body` once the app shows all three headers. Both contacts get their own groups back afterwards.
        @MainActor private func withGroupedRoster(_ body: @escaping @Sendable (AppAccessor) async throws -> Void) async throws {
            try await UISeededApp.withSeededApp { app in
                try await app.waitForContactRow(TestCredentials.bob)
                try await CLIProcess.withProcess { cli in
                    try await cli.seedAccount(TestCredentials.alice)
                    let bob = Self.bob
                    let carol = TestCredentials.carol.jid
                    try await cli.restoreGroupsOnCleanup(of: bob)
                    try await cli.restoreGroupsOnCleanup(of: carol)
                    try #require(try await cli.run(["roster", "group", carol, "--set", "Family"]).exitCode == 0)
                    try #require(try await cli.run(["roster", "group", bob, "--set", "Friends", "--set", "Work"]).exitCode == 0)
                    for group in ["Friends", "Work", "Family"] {
                        try await app.waitForElement(identifier: "contact-list-group-header-\(group)", timeout: TestTimeout.event)
                    }
                    try await body(app)
                }
            }
        }

        /// Waits until Bob's Contact Info lists exactly `expected` as his groups, in any order.
        @MainActor private static func expectGroups(_ expected: Set<String>, in app: AppAccessor) async throws {
            try await app.waitForElement(identifier: "contact-row-\(bob)")
            try await app.rightClick(identifier: "contact-row-\(bob)")
            try await app.contextMenuItem(identifier: "contact-context-get-info")
            try await app.waitForElement(identifier: "contact-info-group")
            let deadline = ContinuousClock.now.advanced(by: TestTimeout.event)
            var groups: Set<String> = []
            repeat {
                let value = try await app.value(identifier: "contact-info-group") ?? ""
                groups = Set(value.components(separatedBy: ", ").filter { !$0.isEmpty && $0 != "None" })
                if groups == expected { break }
                try await Task.sleep(for: .milliseconds(200))
            } while ContinuousClock.now < deadline
            #expect(groups == expected)
            try await app.pressKey(CGKeyCode(kVK_ANSI_W), modifiers: .maskCommand)
            try await app.waitForAbsence(identifier: "contact-info-group")
        }
    }
}
