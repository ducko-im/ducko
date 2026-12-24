import ApplicationServices
import Foundation

/// The role of a link, which the Accessibility headers name no constant for.
private let linkRole = "AXLink"

/// Reading and driving the rows of a grouped settings form: the value a labeled row shows, a toggle's state, and a
/// collapsible section.
extension AppAccessor {
    /// The text right after `label` under `identifier`, the value a row such as `LabeledContent` shows. Nil when the
    /// label is absent, and "" when nothing follows it. A link counts as text, so a row showing an address as a link
    /// reads as that address. A row whose value is still loading reads as the next row's label.
    func rowValue(label: String, underIdentifier identifier: String) async throws -> String? {
        try await retryOnStaleElement(identifier: identifier) {
            let container = try self.axDriver.resolveElement(identifier: identifier)
            var texts: [String] = []
            _ = self.axDriver.findDescendant(in: container, roles: [kAXStaticTextRole, linkRole]) { element in
                let text = self.axDriver.elementRole(of: element) == linkRole
                    ? self.axDriver.segmentLabel(of: element)
                    : self.axDriver.elementText(of: element)
                if let text, !text.isEmpty { texts.append(text) }
                return false
            }
            guard let index = texts.firstIndex(of: label) else { return nil }
            return texts.indices.contains(index + 1) ? texts[index + 1] : ""
        }
    }

    /// Whether the toggle with `identifier` is on. Retries and throws like `isEnabled(identifier:)`.
    func isOn(identifier: String) async throws -> Bool {
        try await retryOnStaleElement(identifier: identifier) {
            let element = try self.axDriver.resolveElement(identifier: identifier)
            guard let value = self.axDriver.readAttribute(element, kAXValueAttribute) as? NSNumber else {
                throw TestHarnessError.elementNotFound(identifier: identifier)
            }
            return value.boolValue
        }
    }

    /// Expands the collapsible form section whose header carries `headerIdentifier`, unless `probe`, an element only
    /// the expanded section shows, is already there. Presses the section's disclosure triangle, or the header itself
    /// when the section draws none, then waits for `probe`.
    func expandSection(headerIdentifier: String, revealing probe: String) async throws {
        if (try? axDriver.resolveElement(identifier: probe)) != nil { return }
        try await retryOnStaleElement(identifier: headerIdentifier) {
            let header = try self.axDriver.resolveElement(identifier: headerIdentifier)
            let toggle = self.sectionDisclosure(of: header) ?? header
            try self.axDriver.perform(action: kAXPressAction, on: toggle, identifier: headerIdentifier)
        }
        try await waitForElement(identifier: probe)
    }

    /// The accessibility role of the element with `identifier`. Retries and throws like `isEnabled(identifier:)`.
    func role(identifier: String) async throws -> String {
        try await retryOnStaleElement(identifier: identifier) {
            let element = try self.axDriver.resolveElement(identifier: identifier)
            guard let role = self.axDriver.elementRole(of: element) else {
                throw TestHarnessError.elementNotFound(identifier: identifier)
            }
            return role
        }
    }

    /// The disclosure triangle beside a section header, found within a few levels above it, or nil when the section
    /// draws none.
    private func sectionDisclosure(of header: AXUIElement) -> AXUIElement? {
        if axDriver.elementRole(of: header) == kAXDisclosureTriangleRole { return header }
        var ancestor = header
        for _ in 0 ..< 3 {
            guard let parent = axDriver.parentElement(of: ancestor) else { return nil }
            ancestor = parent
            if let triangle = axDriver.findDescendant(in: ancestor, role: kAXDisclosureTriangleRole, where: { _ in true }) {
                return triangle
            }
        }
        return nil
    }
}
