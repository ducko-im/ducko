import AppKit
import ApplicationServices

// Works the More Details disclosure group of the account's My Profile window, which System Events cannot drive.
// `expand` opens it: its disclosure triangle advertises no accessibility action, and neither AXPress nor a click on its
// label opens it, so this posts a mouse click on the chevron at the triangle's left end. The click goes to the HID event
// tap and moves the real pointer, so run it in the VM. `add-email` presses Add Email under it,
// whose label System Events cannot read, and waits for the new entry.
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

func axValue(_ element: AXUIElement, _ name: String) -> AXValue? {
    guard let value = attribute(element, name), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
    return unsafeBitCast(value, to: AXValue.self)
}

func frame(_ element: AXUIElement) -> CGRect? {
    guard let positionValue = axValue(element, kAXPositionAttribute), let sizeValue = axValue(element, kAXSizeAttribute) else {
        return nil
    }
    var position = CGPoint.zero
    var size = CGSize.zero
    guard AXValueGetValue(positionValue, .cgPoint, &position), AXValueGetValue(sizeValue, .cgSize, &size) else { return nil }
    return CGRect(origin: position, size: size)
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
_ = NSApplication.shared
let application = AXUIElementCreateApplication(pid)
let windowContentID = "profile-window|\(arguments[2])"

func profileWindow() -> (window: AXUIElement, content: AXUIElement)? {
    for window in (attribute(application, kAXWindowsAttribute) as? [AXUIElement]) ?? [] {
        if let content = find(in: window, matching: { attribute($0, kAXIdentifierAttribute) as? String == windowContentID }) {
            return (window, content)
        }
    }
    return nil
}

func moreDetails() -> AXUIElement? {
    guard let content = profileWindow()?.content else { return nil }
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

func isTriangle(at point: CGPoint) -> Bool {
    var element: AXUIElement?
    guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &element) == .success,
          let element else { return false }
    var owner: pid_t = 0
    AXUIElementGetPid(element, &owner)
    return owner == pid && attribute(element, kAXRoleAttribute) as? String == kAXDisclosureTriangleRole
}

func click(at point: CGPoint) {
    let source = CGEventSource(stateID: .hidSystemState)
    CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
    usleep(100_000)
    for type in [CGEventType.leftMouseDown, .leftMouseUp] {
        let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
        event?.setIntegerValueField(.mouseEventClickState, value: 1)
        event?.post(tap: .cghidEventTap)
        usleep(60000)
    }
}

guard let window = profileWindow()?.window else { fail("The My Profile window for \(arguments[2]) not found") }

switch arguments[3] {
case "expand":
    if isExpanded() {
        print("More Details is expanded")
        exit(0)
    }
    guard let triangle = triangle(), let triangleFrame = frame(triangle) else { fail("The More Details disclosure triangle not found") }
    NSRunningApplication(processIdentifier: pid)?.activate()
    _ = AXUIElementSetAttributeValue(application, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    _ = AXUIElementPerformAction(window, kAXRaiseAction as CFString)
    guard waitUntil(seconds: 2, { attribute(application, kAXFrontmostAttribute) as? Bool == true }) else {
        fail("DuckoUITest did not come to the front")
    }
    usleep(300_000)
    // The chevron sits somewhere in the triangle's leading part, and a click on its label does nothing, so try points
    // from the leading edge inward, each only where the triangle itself is under the pointer.
    let y = triangleFrame.midY
    for offset in stride(from: 4.0, through: min(48.0, triangleFrame.width), by: 6.0) {
        let point = CGPoint(x: triangleFrame.minX + offset, y: y)
        guard isTriangle(at: point) else { continue }
        click(at: point)
        if waitUntil(seconds: 0.6, isExpanded) {
            guard waitUntil(seconds: 3, {
                moreDetails().map { find(in: $0) { attribute($0, kAXIdentifierAttribute) as? String == "profile-given-name-field" } != nil } ?? false
            }) else { fail("More Details opened without its fields") }
            print("More Details is expanded")
            exit(0)
        }
    }
    fail("More Details did not expand")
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
