# SwiftUI Focus Patterns Reference

## Table of Contents

- [@FocusState](#focusstate)
- [Making Views Focusable](#making-views-focusable)
- [Focused Values for Commands and Menus](#focused-values-for-commands-and-menus)
- [Default Focus](#default-focus)
- [Focus Scope and Sections](#focus-scope-and-sections)
- [Focus Effects](#focus-effects)
- [Search Focus](#search-focus)
- [Common Pitfalls](#common-pitfalls)

## @FocusState

Always mark `@FocusState` as `private`. Use `Bool` for a single field, an optional `Hashable` enum for multiple fields.

### Single field

```swift
@FocusState private var isFocused: Bool

TextField("Email", text: $email)
    .focused($isFocused)
```

### Multiple fields

```swift
enum Field: Hashable { case name, email, password }
@FocusState private var focusedField: Field?

TextField("Name", text: $name)
    .focused($focusedField, equals: .name)
TextField("Email", text: $email)
    .focused($focusedField, equals: .email)
```

Set `focusedField = .email` to move focus programmatically; set `nil` to dismiss the keyboard.

### `focused(_:)` vs `focused(_:equals:)` with nested views

`.focused($bool)` reports `true` when the modified view *or any focusable descendant* has focus. `.focused($enum, equals:)` reports its value only when that specific view receives focus.

```swift
enum Focus: Hashable { case container, field }
@FocusState private var focus: Focus?

VStack {
    TextField("Name", text: $name)
        .focused($focus, equals: .field)
}
.focusable()
.focused($focus, equals: .container)
```

With `focused(_:equals:)` and a single `@FocusState`, SwiftUI distinguishes the container *receiving* focus from the container merely *containing* focus.

### `isFocused` environment value

Read-only environment value that returns `true` when the nearest focusable ancestor has focus. Useful for styling non-focusable child views.

```swift
struct HighlightWrapper: View {
    @Environment(\.isFocused) private var isFocused

    var body: some View {
        content
            .background(isFocused ? Color.accentColor.opacity(0.1) : .clear)
    }
}
```

## Making Views Focusable

### `.focusable(_:)`

Makes a non-text-input view participate in the focus system. Focused views can respond to keyboard events via `onKeyPress` and menu commands like Edit > Delete via `onDeleteCommand`.

```swift
struct SelectableCard: View {
    @FocusState private var isFocused: Bool

    var body: some View {
        CardContent()
            .focusable()
            .focused($isFocused)
            .border(isFocused ? Color.accentColor : .clear)
            .onDeleteCommand { deleteCard() }
    }
}
```

### `.focusable(_:interactions:)` (iOS 17+)

Controls which focus-driven interactions the view supports via `FocusInteractions`:

- `.activate` -- Button-like: only focusable when system-wide keyboard navigation is on (macOS/iOS)
- `.edit` -- Captures keyboard/Digital Crown input
- `.automatic` -- Platform default (both activate and edit)

```swift
MyTapGestureView(...)
    .focusable(interactions: .activate)
```

Use `.activate` for custom button-like views that should match system keyboard-navigation behavior.

## Focused Values for Commands and Menus

Focused values let parent views (App, Scene, Commands) read state from whichever view currently has focus. Use for enabling/disabling menu commands based on the focused document or selection.

### Declare with `@Entry`

```swift
extension FocusedValues {
    @Entry var selectedDocument: Binding<Document>?
}
```

Focused values are typically optional (default is `nil` when no view publishes them), but you can also use non-optional entries when you have a sensible default value.

### Publish from views

```swift
// View-scoped: available when this view (or descendant) has focus
.focusedValue(\.selectedDocument, $document)

// Scene-scoped: available when this scene has focus
.focusedSceneValue(\.selectedDocument, $document)
```

### Consume in commands

`@FocusedValue` reads the value; `@FocusedBinding` unwraps a `Binding` automatically.

```swift
@main
struct MyApp: App {
    @FocusedBinding(\.selectedDocument) var document

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
        .commands {
            CommandGroup(after: .pasteboard) {
                Button("Duplicate") { document?.duplicate() }
                    .disabled(document == nil)
            }
        }
    }
}
```

### `@FocusedObject` (iOS 16+)

For `ObservableObject` types. The view invalidates when the focused object changes.

```swift
// Publish
.focusedObject(myObservableModel)

// Consume
@FocusedObject var model: MyModel?
```

Scene-scoped variant: `.focusedSceneObject(_:)`.

## Default Focus

### `.defaultFocus(_:_:priority:)` (iOS 17+, macOS 13+, tvOS 16+)

Prefer `.defaultFocus` over setting `@FocusState` in `onAppear` for initial focus placement.

```swift
@FocusState private var focusedField: Field?

VStack {
    TextField("Name", text: $name)
        .focused($focusedField, equals: .name)
    TextField("Email", text: $email)
        .focused($focusedField, equals: .email)
}
.defaultFocus($focusedField, .email)
```

**Priority**: `.automatic` (default) applies on window appearance and programmatic focus changes. `.userInitiated` also applies during user-driven focus navigation.

**Not with a list that can become empty (macOS)**: when a window opens with rows and its last row goes, `.defaultFocus` gives the keyboard back to the empty list, whatever `@FocusState` is set to afterwards, also after a delay. There, leave `.defaultFocus` out. Set the opening focus with DuckoUI's `takesKeyboardOnOpen` (`Sources/DuckoUI/Shared/View+KeyboardOnOpen.swift`), and move it in `onChange` when the list becomes empty or gets its first row, as `BookmarkListView` does. Test such a window both opened empty and opened with rows.

### `prefersDefaultFocus(_:in:)` (macOS/tvOS/watchOS)

Used with `.focusScope(_:)` to mark a preferred default target within a scoped region.

### `resetFocus` environment action (macOS/tvOS/watchOS)

Re-evaluates default focus within a namespace.

```swift
@Namespace var scopeID
@Environment(\.resetFocus) private var resetFocus

Button("Reset") { resetFocus(in: scopeID) }
```

## Focus Scope and Sections

### `.focusScope(_:)` (macOS/tvOS/watchOS)

Limits default focus preferences to a namespace. Use with `prefersDefaultFocus` and `resetFocus`.

### `.focusSection()` (macOS 13+, tvOS 15+)

Guides directional and sequential focus movement through a group of focusable descendants. Useful when focusable views are spatially separated and directional navigation would otherwise skip them.

```swift
HStack {
    VStack { Button("1") {}; Button("2") {}; Spacer() }
    Spacer()
    VStack { Spacer(); Button("A") {}; Button("B") {} }
        .focusSection()
}
```

Without `.focusSection()`, swiping right from buttons 1/2 finds nothing. With it, the VStack receives directional focus and delivers it to its first focusable child.

## Focus Effects

### `.focusEffectDisabled(_:)`

Suppresses the system focus ring (macOS) or hover effect. Use when providing custom focus visuals.

```swift
MyCustomCard()
    .focusable()
    .focusEffectDisabled()
    .overlay { customFocusRing }
```

`isFocusEffectEnabled` environment value reads the current state.

### Shape of the focus ring

Without a shape of its own, the ring of a `Menu` with a plain button style is drawn tight around the label's content and runs through its first letter. Give the label a shape after its padding and background: `.contentShape(.focusEffect, .rect(cornerRadius: 5))`. Put negative padding that cancels the label's padding for layout outside the `Menu`, not inside the label. Moving that padding alone widens the view's frame but not the drawn ring, so judge the ring from a capture. `HeaderPullDown` in `StatusBarView.swift` is the example.

## Search Focus

### `.searchFocused(_:)` / `.searchFocused(_:equals:)`

Bind focus state to the search field associated with the nearest `.searchable` modifier. Works like `.focused` but targets the search bar.

```swift
@FocusState private var isSearchFocused: Bool

NavigationStack {
    ContentView()
        .searchable(text: $query)
        .searchFocused($isSearchFocused)
}

// Programmatically focus the search bar
Button("Search") { isSearchFocused = true }
```

## Common Pitfalls

### Redundant `@FocusState` writes revoke focus

`.focusable()` + `.focused()` handles focus-on-click natively. Adding a tap gesture that *also* writes to `@FocusState` triggers a redundant state write, causing a second body evaluation that revokes focus. The result: focus briefly appears then disappears, and key commands like `onDeleteCommand` stop working.

```swift
// WRONG -- tap gesture redundantly sets focus, causing double evaluation
CardView()
    .focusable()
    .focused($isFocused)
    .onTapGesture { isFocused = true }  // Remove this line

// CORRECT -- let .focusable() + .focused() handle it
CardView()
    .focusable()
    .focused($isFocused)
```

A macOS `List` is the exception: it does not take focus on a click, so a tap that sets its focus state is what gives it focus. See "Keyboard Focus After a Click (macOS)" in [list-patterns.md](list-patterns.md).

### Ambiguous focus bindings

Binding the same enum case to multiple views is ambiguous. SwiftUI picks the first candidate and emits a runtime warning.

```swift
// WRONG -- .name bound to two views
TextField("Name", text: $name)
    .focused($focusedField, equals: .name)
TextField("Full Name", text: $fullName)
    .focused($focusedField, equals: .name)  // ambiguous
```

Always use distinct enum cases for each focusable view.

### `.onAppear` focus timing

Setting `@FocusState` in `.onAppear` may fail if the view tree hasn't settled. Prefer `.defaultFocus` (iOS 17+) for reliable initial focus, except in a window whose list can become empty on macOS (see `.defaultFocus` above). If you must use `.onAppear`, wrap in `DispatchQueue.main.async` as a last resort. In Swift concurrency code, the same deferral is `Task { focusedField = … }`, which runs one main-actor turn later.

### Missing `.focusable()` for non-text views

`TextField` and `SecureField` are implicitly focusable. Custom views (stacks, shapes, images) are not. Forgetting `.focusable()` means `.focused()` bindings have no effect and key event handlers never fire.

### A Return-to-send field ignores keypad Enter and Shift+Return (macOS)

For a `TextField(axis: .vertical)` that sends on Return (observed on macOS 27):

- Match the keypad's Enter key as well. `.onKeyPress(.return)` does not fire for it; `KeyEquivalent("\u{3}")` does.
- Insert the line break in the handler. Returning `.ignored` for Shift+Return leaves the text unchanged.
- Insert it through a `TextSelection` binding. Count the cursor offset in UTF-16, because a newline after a carriage return joins it into one `Character`.

```swift
@State private var selection: TextSelection?

TextField("Message", text: $text, selection: $selection, axis: .vertical)
    .onKeyPress(keys: [.return, KeyEquivalent("\u{3}")], phases: .down) { keyPress in
        if keyPress.modifiers.isDisjoint(with: [.shift, .option]) {
            send()
        } else {
            insertLineBreak()
        }
        return .handled
    }

private func insertLineBreak() {
    var selected = text.endIndex ..< text.endIndex
    if case let .selection(range) = selection?.indices {
        selected = range.clamped(to: text.startIndex ..< text.endIndex)
    }
    let cursorOffset = text.utf16.distance(from: text.startIndex, to: selected.lowerBound) + 1
    text.replaceSubrange(selected, with: "\n")
    selection = TextSelection(insertionPoint: String.Index(utf16Offset: cursorOffset, in: text))
}
```

The responder-chain route, `NSApp.sendAction` with `insertNewlineIgnoringFieldEditor(_:)` and a nil target, is unconfirmed. It returned `false` and inserted nothing while key events were posted to the process by PID: the app had been activated, yet `NSApp.keyWindow` was nil. It was not tried with a key window. Check it only with the app's window as the key window.

### Probing key handling in-process (macOS)

- A key event delivered with `NSApp.sendEvent` does not become `NSApp.currentEvent`. Reading `keyCode` from a `currentEvent` whose `type` is not `.keyDown` or `.keyUp` raises an exception, which AppKit logs as "Exception detected while handling key input". Check `type` first, or use the event `keyDown(with:)` receives.
- A probe launched as a bare binary gets no key window, and `NSApp.target(forAction:to:from:)` returns nil, until it calls `setActivationPolicy(.regular)` and `NSApp.activate(ignoringOtherApps: true)`. That deprecated form is the one observed to work; plain `NSApp.activate()` is untested there.

### Text field focus from AppKit and dead keys (macOS)

- Moving focus into a `TextField(selection:)` with `makeFirstResponder` and then delivering a dead key (such as ⌥E or ⌥N on a US layout) commits the accent as plain text. The field's next layout pass sets its selection, which commits the composition in progress. Call `window.contentView?.layoutSubtreeIfNeeded()` right after the responder change. A field without `selection:` composes normally.
- Focusing a field through `@FocusState` selects its whole text. To put the cursor at the end, set the `selection` binding one `Task` hop later.
- `.accessibilityIdentifier` on a `TextField` lands on SwiftUI's accessibility proxy, not on the AppKit field, so AppKit code cannot find the field by identifier.
- A dead key's `NSEvent` has empty `characters` and `charactersIgnoringModifiers`. Classify keys by `keyCode`.
- Verify dead keys and IME with the real input system. Offscreen probes never compose them.
- When AppKit code remembers the first responder to give the keyboard back later, hold it `weak`. A strong reference keeps the responder of a SwiftUI control alive after the control is gone, and asking it anything then crashes with "Attempted to read an unowned reference". Before asking a view anything, `acceptsFirstResponder` included, check that it is still in the window, as `KeyboardFocus` (`Sources/DuckoUI/Shared/KeyboardFocus.swift`) does.
- Verify a focus fix with a posted mouse click in the VM, not only with an accessibility press. A click can move the first responder before the control's action runs, as a click on a picture in a table row does, while `AXPress` leaves it where it is.
