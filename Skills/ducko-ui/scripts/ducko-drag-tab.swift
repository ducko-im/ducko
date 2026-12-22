import AppKit
import ApplicationServices

// Drags a tab of the chat window's tab bar with posted mouse events, then prints the tabs in their new order, one
// identity per line. `before` and `after` drop it directly beside the target tab. `hold-start` and `hold-end` hold it at
// that edge of the bar until it is the first or last tab, for at most 30 seconds, or for the given seconds.
// The events go to the HID event tap and move the real pointer, so run it in the VM, with the chat window in front.
// Usage: swift ducko-drag-tab.swift <pid> <jid> before|after <target-jid>
//        swift ducko-drag-tab.swift <pid> <jid> hold-start|hold-end [<seconds>]

struct Chip {
    let identity: String
    let frame: CGRect
}

let chipPrefix = "chat-tab-"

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

let usage = "Usage: swift ducko-drag-tab.swift <pid> <jid> before|after <target-jid> | hold-start|hold-end [<seconds>]"
let arguments = CommandLine.arguments
guard arguments.count >= 4, let pid = Int32(arguments[1]), pid > 0 else { fail(usage) }
let jid = arguments[2]
let action = arguments[3]
guard AXIsProcessTrusted() else { fail("Accessibility permission is required") }
// Set on the system-wide element, the timeout covers every element; set on one element, it covers that one alone.
AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 2)
let application = AXUIElementCreateApplication(pid)

let windows = (attribute(application, kAXWindowsAttribute) as? [AXUIElement]) ?? []
guard let chatWindow = windows.first(where: { identifier($0) == "chat" }) else { fail("chat window not found") }
guard let bar = find(in: chatWindow, matching: { identifier($0) == "chat-tab-bar" }), let barFrame = frame(bar) else {
    fail("chat tab bar not found")
}

/// The tabs in order, those scrolled out of view included.
func chips() -> [Chip] {
    children(bar).compactMap { element in
        guard let id = identifier(element), id.hasPrefix(chipPrefix), let frame = frame(element) else { return nil }
        return Chip(identity: String(id.dropFirst(chipPrefix.count)), frame: frame)
    }
}

func order() -> [String] {
    chips().map(\.identity)
}

/// Whether `identity` is `jid`, alone or with the account after a "|". Compared by its bytes, since Swift equates composed
/// and decomposed letters, which are different addresses here. A room occupant's nickname can hold a "|" too, so what
/// follows one counts as an account only with an "@" and without another "|".
func isTab(_ identity: String, for jid: String) -> Bool {
    if identity.utf8.elementsEqual(jid.utf8) { return true }
    let prefix = "\(jid)|".utf8
    guard identity.utf8.starts(with: prefix) else { return false }
    let accountPart = identity.utf8.dropFirst(prefix.count)
    return accountPart.contains(UInt8(ascii: "@")) && !accountPart.contains(UInt8(ascii: "|"))
}

/// The first tab for a tab identity or a JID without the account. Fails when there is none or it is not fully in view.
func index(of jid: String, in chips: [Chip]) -> Int {
    guard let index = chips.firstIndex(where: { isTab($0.identity, for: jid) }) else {
        fail("no tab for \(jid)")
    }
    // The bar rounds its scroll offset, which can put a tab at its edge a fraction out of view.
    guard barFrame.insetBy(dx: -1, dy: 0).contains(chips[index].frame) else {
        fail("the tab for \(jid) is not fully in view; scroll it into view first, such as with ducko-chat-tabs.sh select")
    }
    return index
}

// MARK: - Where to drag

let startChips = chips()
let sourceIndex = index(of: jid, in: startChips)
let source = startChips[sourceIndex]
/// The middle of a tab lies outside its leading slot, where a drag is ignored. It is also farther from the tab's edges
/// than the zone at the bar's edges where a held tab scrolls the bar, so a drop beside a tab in view scrolls nothing.
let press = CGPoint(x: source.frame.midX, y: source.frame.midY)
let endX: CGFloat
/// How long to hold at the edge, or nil to hold until the tab is at the end.
var holdSeconds: Double?
/// The order the drag has to lead to, or nil when it depends on how far the bar scrolls in the given time.
var expectedOrder: [String]?
let isHold = action.hasPrefix("hold-")

/// The order the tabs have once the dragged one is at `index`.
func order(movingSourceTo index: Int) -> [String] {
    var reordered = startChips.map(\.identity)
    reordered.remove(at: sourceIndex)
    reordered.insert(source.identity, at: index)
    return reordered
}

switch action {
case "before", "after":
    guard arguments.count == 5 else { fail(usage) }
    let targetIndex = index(of: arguments[4], in: startChips)
    guard targetIndex != sourceIndex else { fail("\(jid) and \(arguments[4]) name the same tab") }
    let target = startChips[targetIndex]
    let targetPlace = targetIndex > sourceIndex ? targetIndex - 1 : targetIndex
    let endIndex = action == "before" ? targetPlace : targetPlace + 1
    guard endIndex != sourceIndex else { fail("the tab for \(jid) is already directly \(action) \(arguments[4])") }
    expectedOrder = order(movingSourceTo: endIndex)
    // Moving right, the tab leaves a gap that the tabs up to its new place move left to close. So its trailing edge comes
    // to rest at the target's old edge, give or take the space between tabs. Moving left, its leading edge does.
    let edge = action == "before" ? target.frame.minX : target.frame.maxX
    let leadingX = targetIndex > sourceIndex ? edge - source.frame.width : edge
    endX = leadingX + source.frame.width / 2
case "hold-start", "hold-end":
    if arguments.count == 5 {
        guard let seconds = Double(arguments[4]), seconds >= 0 else { fail(usage) }
        holdSeconds = seconds
    } else if arguments.count > 5 {
        fail(usage)
    }
    let toStart = action == "hold-start"
    let endIndex = toStart ? 0 : startChips.count - 1
    guard sourceIndex != endIndex else { fail("the tab for \(jid) is already the \(toStart ? "first" : "last") one") }
    if holdSeconds == nil {
        expectedOrder = order(movingSourceTo: endIndex)
    }
    // The bar scrolls faster the farther out the pointer is. This close to the edge it scrolls slowly enough that a hold
    // of half a second ends before a long row of tabs does.
    let edgeInset: CGFloat = 10
    endX = toStart ? barFrame.minX + edgeInset : barFrame.maxX - edgeInset
default:
    fail(usage)
}

// MARK: - Dragging

let eventSource = CGEventSource(stateID: .hidSystemState)

func post(_ type: CGEventType, x: CGFloat) {
    let event = CGEvent(mouseEventSource: eventSource, mouseType: type, mouseCursorPosition: CGPoint(x: x, y: press.y), mouseButton: .left)
    event?.setIntegerValueField(.mouseEventClickState, value: 1)
    event?.post(tap: .cghidEventTap)
}

/// Whether the press would land in the chat window rather than on something covering it. The hit test does not reach the
/// tabs themselves: it answers with a group around the window's content.
func pressHitsChatWindow() -> Bool {
    var hit: AXUIElement?
    guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(press.x), Float(press.y), &hit) == .success else { return false }
    while let element = hit {
        if CFEqual(element, chatWindow) { return true }
        hit = attribute(element, kAXParentAttribute).map { unsafeBitCast($0, to: AXUIElement.self) }
    }
    return false
}

post(.mouseMoved, x: press.x)
usleep(300_000)
guard pressHitsChatWindow() else { fail("something covers the tab for \(jid)") }
post(.leftMouseDown, x: press.x)
usleep(60000)
let stepCount = max(1, Int((abs(endX - press.x) / 5).rounded(.up)))
for step in 1 ... stepCount {
    post(.leftMouseDragged, x: press.x + (endX - press.x) * CGFloat(step) / CGFloat(stepCount))
    usleep(30000)
}
if let holdSeconds {
    Thread.sleep(forTimeInterval: holdSeconds)
} else if isHold {
    // The tab takes the end place a little before the bar has scrolled all the way. Released then, it would come to rest
    // partly out of view, so hold it until nothing moves anymore.
    var lastFrames: [CGRect] = []
    _ = waitUntil(seconds: 30) {
        let current = chips()
        defer { lastFrames = current.map(\.frame) }
        return current.map(\.identity) == expectedOrder && current.map(\.frame) == lastFrames
    }
}
post(.leftMouseUp, x: endX)

// The released tab glides to its place. Wait that out, so whatever runs next finds every tab where it stays.
usleep(500_000)
if let expectedOrder, !waitUntil(seconds: 2, { order() == expectedOrder }) {
    fail("the tab for \(jid) did not get there; the tabs are now \(order().joined(separator: ", "))")
}
print(order().joined(separator: "\n"))
