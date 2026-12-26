import AppKit
import ApplicationServices

// Moves the pointer onto a message in the chat window, clicks a button of the bar that shows beside it, and waits for
// what the button opens: the reaction picker, the reply compose bar or the "…" menu.
// The events go to the HID event tap and move the real pointer, so run it in the VM, with the chat window in front.
// Usage: swift ducko-hover-action.swift <pid> react|reply|more <text, or empty for the last message>

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("ERROR: \(message)\n".utf8))
    exit(1)
}

func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
    return value
}

func identifier(_ element: AXUIElement) -> String? {
    attribute(element, kAXIdentifierAttribute) as? String
}

func role(_ element: AXUIElement) -> String? {
    attribute(element, kAXRoleAttribute) as? String
}

func children(_ element: AXUIElement) -> [AXUIElement] {
    (attribute(element, kAXChildrenAttribute) as? [AXUIElement]) ?? []
}

/// The elements that match, in tree order. What lies inside a match is not searched.
func findAll(in element: AXUIElement, depth: Int = 0, matching predicate: (AXUIElement) -> Bool) -> [AXUIElement] {
    guard depth < 40 else { return [] }
    if predicate(element) { return [element] }
    return children(element).flatMap { findAll(in: $0, depth: depth + 1, matching: predicate) }
}

func find(in element: AXUIElement, identifier wanted: String) -> AXUIElement? {
    findAll(in: element) { identifier($0) == wanted }.first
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

/// What `probe` returns once it is no longer nil, or nil after `seconds`.
func wait<T>(seconds: Double, for probe: () -> T?) -> T? {
    let deadline = Date().addingTimeInterval(seconds)
    repeat {
        if let result = probe() { return result }
        usleep(50000)
    } while Date() < deadline
    return probe()
}

let usage = "Usage: swift ducko-hover-action.swift <pid> react|reply|more <text>"
let arguments = CommandLine.arguments
guard arguments.count == 4, let pid = Int32(arguments[1]), pid > 0, ["react", "reply", "more"].contains(arguments[2]) else { fail(usage) }
let action = arguments[2]
let text = arguments[3]
guard AXIsProcessTrusted() else { fail("Accessibility permission is required") }
// Set on the system-wide element, the timeout covers every element; set on one element, it covers that one alone.
AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 2)
let application = AXUIElementCreateApplication(pid)

let windows = (attribute(application, kAXWindowsAttribute) as? [AXUIElement]) ?? []
guard let chatWindow = windows.first(where: { identifier($0) == "chat" }) else { fail("chat window not found") }
guard let messageList = find(in: chatWindow, identifier: "message-list"),
      let listFrame = findAll(in: messageList, matching: { role($0) == kAXScrollAreaRole }).first.flatMap(frame)
else { fail("message list not found") }

// MARK: - What the button opens

/// The titles of an open menu in the chat, separators left out.
func openMenuItems() -> [String] {
    let roots = children(application).filter { role($0) == kAXMenuRole } + [messageList]
    let menu = roots.lazy.flatMap { findAll(in: $0) { role($0) == kAXMenuRole } }.first
    return menu.map { children($0).compactMap { attribute($0, kAXTitleAttribute) as? String }.filter { !$0.isEmpty } } ?? []
}

/// Says that what the button opens is open, or nil while it is not.
func whatIsOpen() -> String? {
    switch action {
    case "react":
        let isOpen = !findAll(in: chatWindow) { identifier($0)?.hasPrefix("reaction-pick-") == true }.isEmpty
        return isOpen ? "Reaction picker opened" : nil
    case "reply":
        return find(in: chatWindow, identifier: "reply-compose-bar") != nil ? "Reply compose bar opened" : nil
    default:
        let items = openMenuItems()
        return items.isEmpty ? nil : "Menu opened: \(items.joined(separator: ", "))"
    }
}

// Something open already would pass for what the click opens.
guard whatIsOpen() == nil else { fail("what the \(action) button opens is open already; close it first") }

// MARK: - The message

/// Whether the bubble, or something in it such as a file card, shows `text`.
func shows(_ text: String, _ element: AXUIElement) -> Bool {
    [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute].contains { (attribute(element, $0) as? String)?.contains(text) == true }
        || children(element).contains { shows(text, $0) }
}

let bubbles = findAll(in: messageList) { identifier($0)?.hasPrefix("message-bubble-") == true }
guard let bubble = text.isEmpty ? bubbles.last : bubbles.first(where: { shows(text, $0) }) else { fail("no matching message found") }
guard let visibleFrame = frame(bubble)?.intersection(listFrame), !visibleFrame.isEmpty else {
    fail("the message is scrolled out of view")
}

/// The middle of a button of the bar that shows, or nil while none does.
func middleOfBarButton(_ name: String) -> CGPoint? {
    find(in: messageList, identifier: "message-hover-\(name)").flatMap(frame).map { CGPoint(x: $0.midX, y: $0.midY) }
}

// MARK: - Pointing and clicking

let eventSource = CGEventSource(stateID: .hidSystemState)

func post(_ type: CGEventType, at point: CGPoint) {
    let event = CGEvent(mouseEventSource: eventSource, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
    event?.setIntegerValueField(.mouseEventClickState, value: type == .mouseMoved ? 0 : 1)
    event?.post(tap: .cghidEventTap)
}

/// Whether a click at `point` would land in the chat window rather than on something covering it.
func hitsChatWindow(_ point: CGPoint) -> Bool {
    var hit: AXUIElement?
    guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit) == .success else { return false }
    while let element = hit {
        if CFEqual(element, chatWindow) { return true }
        hit = attribute(element, kAXParentAttribute).map { unsafeBitCast($0, to: AXUIElement.self) }
    }
    return false
}

let target = CGPoint(x: visibleFrame.midX, y: visibleFrame.midY)
guard hitsChatWindow(target) else { fail("something covers the message") }
// The pointer comes from outside the messages, where no bar shows. One that stays is held by what it opened, and would
// pass for the bar at this message.
post(.mouseMoved, at: CGPoint(x: target.x, y: listFrame.minY - 20))
guard wait(seconds: 2, for: { middleOfBarButton("more") == nil ? true : nil }) != nil else {
    fail("a bar stays at a message, since its picker or menu is open; close it first")
}
post(.mouseMoved, at: CGPoint(x: target.x + 1, y: target.y))
usleep(50000)
post(.mouseMoved, at: target)

guard wait(seconds: 3, for: { middleOfBarButton("more") }) != nil else { fail("no bar shows at the message") }
guard let press = middleOfBarButton(action) else { fail("the bar at the message has no \(action) button") }
guard listFrame.contains(press), hitsChatWindow(press) else { fail("the \(action) button is not in view") }
post(.mouseMoved, at: press)
usleep(200_000)
post(.leftMouseDown, at: press)
usleep(60000)
post(.leftMouseUp, at: press)

guard let opened = wait(seconds: 5, for: whatIsOpen) else { fail("the \(action) button opened nothing") }
print(opened)
