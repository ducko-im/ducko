import ApplicationServices
import Foundation

// Prints the text right after a label under the element with an identifier, the value a row such as LabeledContent
// shows, or an empty line when nothing follows the label. A link counts as text and reads as its title, else its
// description. System Events reads a SwiftUI Link as its role name, "link", on macOS 27, so a row showing an address
// as a link needs this read. Mirrors rowValue in the UI integration suites' AppAccessor+FormRows.swift.
// Usage: swift ducko-row-value.swift PID IDENTIFIER LABEL

/// The role of a link, which the Accessibility headers name no constant for.
let linkRole = "AXLink"

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("ERROR: \(message)\n".utf8))
    exit(1)
}

func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    let result = AXUIElementCopyAttributeValue(element, name as CFString, &value)
    switch result {
    case .success: return value
    case .attributeUnsupported, .noValue: return nil
    default: fail("Accessibility read failed for \(name): \(result.rawValue)")
    }
}

func children(_ element: AXUIElement) -> [AXUIElement] {
    (attribute(element, kAXChildrenAttribute) as? [AXUIElement]) ?? []
}

func find(in element: AXUIElement, depth: Int = 0, matching predicate: (AXUIElement) -> Bool) -> AXUIElement? {
    guard depth < 64 else { return nil }
    if predicate(element) { return element }
    for child in children(element) {
        if let match = find(in: child, depth: depth + 1, matching: predicate) { return match }
    }
    return nil
}

/// The first non-empty string among the attributes, in order.
func text(of element: AXUIElement, _ names: [String]) -> String? {
    for name in names {
        if let text = attribute(element, name) as? String, !text.isEmpty { return text }
    }
    return nil
}

/// The texts of the static texts and links under an element, in tree order.
func collectTexts(in element: AXUIElement, depth: Int = 0, into texts: inout [String]) {
    guard depth < 64 else { return }
    switch attribute(element, kAXRoleAttribute) as? String {
    case kAXStaticTextRole:
        if let text = text(of: element, [kAXValueAttribute, kAXTitleAttribute]) { texts.append(text) }
    case linkRole:
        if let text = text(of: element, [kAXTitleAttribute, kAXDescriptionAttribute]) { texts.append(text) }
    default:
        break
    }
    for child in children(element) {
        collectTexts(in: child, depth: depth + 1, into: &texts)
    }
}

guard CommandLine.arguments.count == 4, let pid = Int32(CommandLine.arguments[1]), pid > 0 else {
    fail("Expected a process ID, container identifier, and label")
}
guard AXIsProcessTrusted() else { fail("Accessibility permission is required") }
// Set on the system-wide element, the timeout covers every element; set on one element, it covers that one alone.
AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 2)
let application = AXUIElementCreateApplication(pid)
let identifier = CommandLine.arguments[2]
let label = CommandLine.arguments[3]
var container: AXUIElement?
for window in (attribute(application, kAXWindowsAttribute) as? [AXUIElement]) ?? [] {
    container = find(in: window, matching: { attribute($0, kAXIdentifierAttribute) as? String == identifier })
    if container != nil { break }
}
guard let container else { fail("Container \(identifier) not found in process \(pid)") }
var texts: [String] = []
collectTexts(in: container, into: &texts)
guard let index = texts.firstIndex(of: label) else { fail("Label \(label) not found under \(identifier)") }
print(texts.indices.contains(index + 1) ? texts[index + 1] : "")
