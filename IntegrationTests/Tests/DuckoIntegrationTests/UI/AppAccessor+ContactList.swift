import ApplicationServices
import Carbon.HIToolbox
import CoreGraphics

/// Contact list rows picked by the section they sit in, context menu items picked by identifier or by a path into a
/// submenu, found through Accessibility, and a drag onto a group's header or a contact's row, posted as mouse events.
extension AppAccessor {
    /// Identifiers of the items a context submenu adds next to the account's groups, so a group named like one of
    /// them is told apart from it.
    static let builtInGroupItemIdentifiers: Set = ["contact-context-no-group", "contact-context-new-group", "contact-context-add-new-group"]

    /// Presses the item of the shown context menu, or of one of its submenus, whose identifier is `identifier`.
    func contextMenuItem(identifier: String) async throws {
        if let pid = axDriver.pid {
            await Self.activateApp(pid: pid)
        }
        let menu = try await waitForShownContextMenu()
        let itemID = "context-menu/menu-item#\(identifier)"
        guard let item = axDriver.findDescendant(in: menu, role: kAXMenuItemRole, where: {
            self.axDriver.readAttribute($0, kAXIdentifierAttribute) as? String == identifier
        }) else {
            try? await pressKey(CGKeyCode(kVK_Escape), modifiers: [])
            throw TestHarnessError.elementNotFound(identifier: itemID)
        }
        try await pressContextMenuItem(item, identifier: itemID)
    }

    /// Opens the submenus of the shown context menu along `path` by their exact titles, starting among the menu's own
    /// items, and presses the item the last title names. Each title must name exactly one item of its menu. For the
    /// last, built-in items such as No Group don't count, so a group named like one is told apart from it.
    func contextMenuItem(path: [String]) async throws {
        if let pid = axDriver.pid {
            await Self.activateApp(pid: pid)
        }
        var menu = try await waitForShownContextMenu()
        let itemID = "context-menu/menu-item[\(path.joined(separator: " ▸ "))]"
        for (index, title) in path.enumerated() {
            let isLast = index == path.count - 1
            let matches = menuItems(of: menu).filter { item in
                guard axDriver.readAttribute(item, kAXTitleAttribute) as? String == title else { return false }
                guard isLast, let identifier = axDriver.readAttribute(item, kAXIdentifierAttribute) as? String else { return true }
                return !Self.builtInGroupItemIdentifiers.contains(identifier)
            }
            guard matches.count == 1, let item = matches.first else {
                try? await pressKey(CGKeyCode(kVK_Escape), modifiers: [])
                throw TestHarnessError.elementNotFound(identifier: itemID)
            }
            if isLast {
                try await pressContextMenuItem(item, identifier: itemID)
                return
            }
            guard let submenu = axDriver.findDescendant(in: item, role: kAXMenuRole, where: { _ in true }) else {
                try? await pressKey(CGKeyCode(kVK_Escape), modifiers: [])
                throw TestHarnessError.elementNotFound(identifier: itemID)
            }
            // Opens the submenu, as moving the pointer onto the item does.
            _ = AXUIElementPerformAction(item, kAXPressAction as CFString)
            try await Task.sleep(for: .milliseconds(300))
            menu = submenu
        }
    }

    /// Opens the context menu of `jid`'s row in the section of `group`. A contact in several groups has a row in each,
    /// all with the same identifier.
    func rightClickContactRow(jid: String, inGroup group: String) async throws {
        try await showContextMenu(identifier: "contact-row-\(jid)@\(group)") { try self.contactRow(jid: jid, inGroup: group) }
    }

    /// Drags `jid`'s row in the section of `fromGroup` onto the header of `group`, holding Option when `option` is set.
    func dragContactRow(jid: String, fromGroup: String, ontoGroupHeader group: String, option: Bool) async throws {
        let identifier = "contact-row-\(jid)@\(fromGroup)"
        try await retryOnStaleElement(identifier: identifier) {
            let row = try self.contactRow(jid: jid, inGroup: fromGroup)
            let start = try await self.unoccludedCenter(of: row, identifier: identifier)
            let headerID = "contact-list-group-header-\(group)"
            let end = try await self.unoccludedCenter(of: self.axDriver.resolveElement(identifier: headerID), identifier: headerID)
            self.axDriver.postDrag(from: start, to: end, modifiers: option ? .maskAlternate : [])
        }
    }

    /// Drags `jid`'s row in the section of `fromGroup` onto the lower edge of `targetJID`'s row in the section of
    /// `group`, holding Option when `option` is set.
    func dragContactRow(jid: String, fromGroup: String, ontoLowerEdgeOfRowOf targetJID: String, inGroup group: String, option: Bool) async throws {
        let identifier = "contact-row-\(jid)@\(fromGroup)"
        try await retryOnStaleElement(identifier: identifier) {
            let row = try self.contactRow(jid: jid, inGroup: fromGroup)
            let start = try await self.unoccludedCenter(of: row, identifier: identifier)
            let targetID = "contact-row-\(targetJID)@\(group)"
            let end = try await self.edgePoint(of: self.contactRow(jid: targetJID, inGroup: group), identifier: targetID, atTop: false)
            self.axDriver.postDrag(from: start, to: end, modifiers: option ? .maskAlternate : [])
        }
    }

    /// Drags the first row with `identifier` onto the top edge of the first row with `targetIdentifier`, where a drop
    /// lands above that row.
    func dragRow(identifier: String, ontoTopEdgeOf targetIdentifier: String) async throws {
        try await retryOnStaleElement(identifier: identifier) {
            let start = try await self.unoccludedCenter(of: self.axDriver.resolveElement(identifier: identifier), identifier: identifier)
            let end = try await self.edgePoint(of: self.axDriver.resolveElement(identifier: targetIdentifier), identifier: targetIdentifier, atTop: true)
            self.axDriver.postDrag(from: start, to: end, modifiers: [])
        }
    }

    /// A point 3 points inside the top or bottom edge of `target`, once a click at its center would land in its window.
    private func edgePoint(of target: AXUIElement, identifier: String, atTop: Bool) async throws -> CGPoint {
        _ = try await unoccludedCenter(of: target, identifier: identifier)
        guard let frame = axDriver.elementFrame(of: target) else { throw TestHarnessError.elementNotFound(identifier: identifier) }
        return CGPoint(x: frame.midX, y: atTop ? frame.minY + 3 : frame.maxY - 3)
    }

    /// The row of `jid` that follows the header of `group`, before the next header.
    private func contactRow(jid: String, inGroup group: String) throws -> AXUIElement {
        let list = try axDriver.resolveElement(identifier: "contact-list")
        var inSection = false
        // Stops at the contact's row in the section, or at the header after the section.
        let match = AXTraversal.first(in: list, children: { self.axDriver.readAttribute($0, kAXChildrenAttribute) as? [AXUIElement] }, matching: { element in
            guard let identifier = axDriver.readAttribute(element, kAXIdentifierAttribute) as? String else { return false }
            if identifier.hasPrefix("contact-list-group-header-") || identifier == "contact-list-pinned-header" {
                if inSection { return true }
                inSection = identifier == "contact-list-group-header-\(group)"
                return false
            }
            return inSection && Self.isRowIdentifier(identifier, jid: jid)
        })
        guard let match, let identifier = axDriver.readAttribute(match, kAXIdentifierAttribute) as? String, Self.isRowIdentifier(identifier, jid: jid) else {
            throw TestHarnessError.elementNotFound(identifier: "contact-row-\(jid)@\(group)")
        }
        return match
    }

    /// Whether `identifier` is a row identifier of `jid`, plain or account-qualified.
    private static func isRowIdentifier(_ identifier: String, jid: String) -> Bool {
        identifier == "contact-row-\(jid)" || identifier.hasPrefix("contact-row-\(jid)|")
    }

    private func menuItems(of menu: AXUIElement) -> [AXUIElement] {
        (axDriver.readAttribute(menu, kAXChildrenAttribute) as? [AXUIElement] ?? []).filter { axDriver.elementRole(of: $0) == kAXMenuItemRole }
    }
}
