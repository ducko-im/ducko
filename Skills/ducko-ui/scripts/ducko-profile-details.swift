import ApplicationServices

// Works the More Details disclosure group of the account's My Profile window through Swift AX. `expand` presses its
// disclosure triangle and waits for its fields. `add-email` presses Add Email under it, whose label System Events cannot
// read, and waits for the new entry.
// Usage: swift ducko-profile-details.swift <pid> <account-jid> expand|add-email

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("ERROR: \(message)\n".utf8))
    exit(1)
}

func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
    return value
}

func children(_ element: AXUIElement) -> [AXUIElement] {
    (attribute(element, kAXChildrenAttribute) as? [AXUIElement]) ?? []
}

func find(in element: AXUIElement, depth: Int = 0, matching predicate: (AXUIElement) -> Bool) -> AXUIElement? {
    guard depth < 40 else { return nil }
    if predicate(element) { return element }
    for child in children(element) {
        if let match = find(in: child, depth: depth + 1, matching: predicate) { return match }
    }
    return nil
}

func count(in element: AXUIElement, depth: Int = 0, matching predicate: (AXUIElement) -> Bool) -> Int {
    guard depth < 40 else { return 0 }
    return (predicate(element) ? 1 : 0) + children(element).reduce(0) { $0 + count(in: $1, depth: depth + 1, matching: predicate) }
}

func waitUntil(seconds: Double, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    repeat {
        if condition() { return true }
        usleep(50000)
    } while Date() < deadline
    return condition()
}

let arguments = CommandLine.arguments
guard arguments.count == 4, let pid = Int32(arguments[1]), pid > 0, ["expand", "add-email"].contains(arguments[3]) else {
    fail("Usage: swift ducko-profile-details.swift <pid> <account-jid> expand|add-email")
}
guard AXIsProcessTrusted() else { fail("Accessibility permission is required") }
// Set on the system-wide element, the timeout covers every element; set on one element, it covers that one alone.
AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 2)
let application = AXUIElementCreateApplication(pid)
let windowContentID = "profile-window|\(arguments[2])"

func profileContent() -> AXUIElement? {
    for window in (attribute(application, kAXWindowsAttribute) as? [AXUIElement]) ?? [] {
        if let content = find(in: window, matching: { attribute($0, kAXIdentifierAttribute) as? String == windowContentID }) {
            return content
        }
    }
    return nil
}

func moreDetails() -> AXUIElement? {
    guard let content = profileContent() else { return nil }
    return find(in: content) { attribute($0, kAXIdentifierAttribute) as? String == "profile-more-details" }
}

func triangle() -> AXUIElement? {
    guard let group = moreDetails() else { return nil }
    return find(in: group) { attribute($0, kAXRoleAttribute) as? String == kAXDisclosureTriangleRole }
}

func isExpanded() -> Bool {
    guard let triangle = triangle() else { return false }
    return (attribute(triangle, kAXValueAttribute) as? NSNumber)?.intValue == 1
}

guard profileContent() != nil else { fail("The My Profile window for \(arguments[2]) not found") }

switch arguments[3] {
case "expand":
    if isExpanded() {
        print("More Details is expanded")
        exit(0)
    }
    guard let triangle = triangle() else { fail("The More Details disclosure triangle not found") }
    guard AXUIElementPerformAction(triangle, kAXPressAction as CFString) == .success else { fail("More Details could not be pressed") }
    guard waitUntil(seconds: 3, {
        isExpanded() && moreDetails().map { find(in: $0) { attribute($0, kAXIdentifierAttribute) as? String == "profile-given-name-field" } != nil } ?? false
    }) else { fail("More Details did not expand") }
    print("More Details is expanded")
case "add-email":
    guard isExpanded(), let group = moreDetails() else { fail("More Details is not expanded") }
    let isRemoveEmail = { (element: AXUIElement) in attribute(element, kAXDescriptionAttribute) as? String == "Remove Email" }
    let before = count(in: group, matching: isRemoveEmail)
    guard let addEmail = find(in: group, matching: {
        attribute($0, kAXRoleAttribute) as? String == kAXButtonRole && attribute($0, kAXDescriptionAttribute) as? String == "Add Email"
    }) else { fail("Add Email not found under More Details") }
    guard AXUIElementPerformAction(addEmail, kAXPressAction as CFString) == .success else { fail("Add Email could not be pressed") }
    guard waitUntil(seconds: 2, { moreDetails().map { count(in: $0, matching: isRemoveEmail) } ?? 0 > before }) else {
        fail("Add Email added no entry")
    }
    print("Added an email entry")
default:
    fail("Unknown action \(arguments[3])")
}
